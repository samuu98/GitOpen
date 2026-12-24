@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

/// One spelling for a file: Windows also has short folder names.
String _real(String path) => File(path).resolveSymbolicLinksSync();

void main() {
  late RemoteSandbox box;

  setUp(() async => box = await RemoteSandbox.create());
  tearDown(() => box.dispose());

  test("another program's lock is named and left alone", () async {
    final tree = p.join(p.dirname(box.colleague), 'tree');
    await git(box.dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
    await git(box.dir, ['branch', '-q', 'other']);
    for (final (folder, lock) in [
      (box.dir, p.join(box.dir, '.git', 'index.lock')),
      (tree, p.join(box.dir, '.git', 'worktrees', 'tree', 'index.lock')),
    ]) {
      File(lock).writeAsStringSync('');
      final result = await box.service.checkout(
        RepoLocation(RepoId.newId(), folder, 'repo'),
        'other',
      );
      expect(result.outcome, ActionOutcome.failed);
      final named = RegExp(
        "lock file '(.*)'",
      ).firstMatch(result.message!)![1]!;
      expect(_real(named), _real(lock));
      expect(result.message, contains('delete that file'));
      expect(box.service.leftLock(result.message!), isNull);
      expect(File(lock).existsSync(), isTrue);
      File(lock).deleteSync();
    }
  });

  test('the lock of a stopped command goes on request only', () async {
    write(box.dir, '.git/hooks/pre-commit', box.gate('exit 0'));
    final file = (await git(box.dir, ['ls-files'])).split('\n').first;
    write(box.dir, file, 'changed\n');
    final process = await box.runner.start(box.dir, [
      '-c',
      'core.lockfilePid=true',
      'commit',
      '-a',
      '-m',
      'held',
    ]);
    await box.reached();
    await box.runner.stop(process, repoDir: box.dir);
    final lock = File(p.join(box.dir, '.git', 'index.lock'));
    if (!lock.existsSync()) {
      markTestSkipped('this system let git remove its lock');
      return;
    }

    await git(box.dir, ['branch', '-q', 'other']);
    final blocked = await box.service.checkout(box.repo, 'other');
    final found = box.service.leftLock(blocked.message!)!;
    expect(_real(found), _real(lock.path));

    // Another command took the lock over, for a while.
    final content = lock.readAsBytesSync();
    final modified = lock.lastModifiedSync();
    lock.writeAsStringSync('taken');
    expect(box.service.leftLock(blocked.message!), isNull);
    lock
      ..writeAsBytesSync(content)
      ..setLastModifiedSync(modified);

    final removed = await box.service.removeLeftLock(found);
    expect(removed.outcome, ActionOutcome.success);
    expect(lock.existsSync(), isFalse);
    expect(
      (await box.service.checkout(box.repo, 'other')).outcome,
      ActionOutcome.success,
    );
  });
}
