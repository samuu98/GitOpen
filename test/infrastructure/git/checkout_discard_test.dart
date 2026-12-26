// Each test runs some fifty git processes.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

T ok<T>(GitResult<T> result) => switch (result) {
  GitSuccess(:final value) => value,
  GitFailure(:final message) => throw TestFailure(message),
};

String refusal<T>(GitResult<T> result) => switch (result) {
  GitFailure(:final message) => message,
  GitSuccess() => throw TestFailure('expected a refusal'),
};

/// Fails the git commands that contain [failing].
final class _FailingRunner extends GitProcessRunner {
  String? failing;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) => args.contains(failing)
      ? throw GitProcessException(args, 128, 'disk full')
      : super.start(
          workingDir,
          args,
          environment: environment,
          startProcess: startProcess,
        );
}

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;
  late _FailingRunner runner;
  late GitCliWriteOperations ops;
  late GitCliRestorePoints points;
  late GitActionsService service;

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(1);
    dir = p.normalize(fixture.path);
    repo = RepoLocation(RepoId.newId(), dir, 'repo');
    runner = _FailingRunner();
    ops = GitCliWriteOperations(runner: runner);
    points = GitCliRestorePoints();
    service = GitActionsService(
      write: ops,
      restorePoints: points,
      resolveProfile: (_) async => null,
      errorText: (e) => e.toString(),
    );
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await commit(dir, {
      '.gitignore': '*.ignored\n',
      'staged.txt': 'one\n',
      'unstaged.txt': 'one\n',
      'both.txt': 'one\n',
      'gone.txt': 'one\n',
      'old name.txt': 'a\nb\nc\n',
      'place': 'a file\n',
      'folder/kept.txt': 'one\n',
    });
    await git(dir, ['branch', 'other']);
  });

  tearDown(() => fixture.dispose());

  Future<String> branch() async =>
      (await git(dir, ['symbolic-ref', '--short', 'HEAD'])).trim();

  Future<String> status() => git(dir, ['status', '--porcelain', '-uall']);

  Future<void> dirty() async {
    write(dir, 'staged.txt', 'staged\n');
    await git(dir, ['add', 'staged.txt']);
    write(dir, 'both.txt', 'staged\n');
    await git(dir, ['add', 'both.txt']);
    write(dir, 'both.txt', 'unstaged over staged\n');
    write(dir, 'unstaged.txt', 'unstaged\n');
    File(p.join(dir, 'gone.txt')).deleteSync();
    await git(dir, ['mv', 'old name.txt', 'new name.txt']);
    write(dir, 'added.txt', 'added\n');
    await git(dir, ['add', 'added.txt']);
    write(dir, 'intended.txt', 'not added yet\n');
    await git(dir, ['add', '-N', 'intended.txt']);
    write(dir, 'new dir/deep/à.txt', 'only here\n');
    write(dir, 'new dir/b.txt', 'only here\n');
  }

  test(
    'lists every file, discards them and the undo gives them back',
    () async {
      await dirty();
      write(dir, 'mine.ignored', 'keep\n');
      final before = await stateOf(dir);
      final selection = ok(await ops.selectDiscard(repo));
      expect(selection.restored.keys, {
        'staged.txt',
        'both.txt',
        'unstaged.txt',
        'gone.txt',
        'old name.txt',
      });
      expect(selection.deleted.keys, {
        'new name.txt',
        'added.txt',
        'intended.txt',
        'new dir/deep/à.txt',
        'new dir/b.txt',
      });
      expect(await stateOf(dir), before, reason: 'listing changes nothing');

      final result = await service.checkout(repo, 'other', discard: selection);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(await branch(), 'other');
      expect(await status(), isEmpty);
      expect(read(dir, 'both.txt'), 'one\n');
      expect(read(dir, 'mine.ignored'), 'keep\n');

      final point = ok(await points.list(repo)).single;
      ok(await points.restore(repo, point.id));
      expect(await stateOf(dir), before);
    },
  );

  test('git names the files it would overwrite, and nothing moves', () async {
    const names = ['network conflict.txt', 'new rejected.txt'];
    await git(dir, ['switch', '-q', 'other']);
    await commit(dir, {for (final name in names) name: 'theirs\n'});
    await git(dir, ['switch', '-q', '-']);
    await commit(dir, {names.first: 'ours\n'});
    write(dir, names.first, 'mine\n');
    var result = await service.checkout(repo, 'other');
    expect(result.outcome, ActionOutcome.failed);
    expect(result.inTheWay, [names.first]);

    await git(dir, ['checkout', '-q', '--', '.']);
    write(dir, names.last, 'mine, new\n');
    final before = await stateOf(dir);
    result = await service.checkout(repo, 'other');
    expect(result.inTheWay, [names.last]);
    expect(await stateOf(dir), before);
  });

  for (final (name, change) in <(String, void Function())>[
    ('a listed file changed', () => write(dir, 'unstaged.txt', 'again\n')),
    ('a file appeared', () => write(dir, 'new dir/late.txt', 'late\n')),
  ]) {
    test('refuses when $name after the list', () async {
      await dirty();
      final selection = ok(await ops.selectDiscard(repo));
      change();
      final before = await stateOf(dir);
      final result = await service.checkout(repo, 'other', discard: selection);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('changed'));
      expect(result.restorePoint, isNull, reason: 'nothing to bring back');
      expect(await stateOf(dir), before);
    });
  }

  test('an ignored file where a tracked one goes back is named', () async {
    File(p.join(dir, 'place')).deleteSync();
    write(dir, 'place/secret.ignored', 'only here\n');
    expect(
      refusal(await ops.selectDiscard(repo)),
      contains('place/secret.ignored'),
    );
    Directory(p.join(dir, 'place')).deleteSync(recursive: true);

    Directory(p.join(dir, 'folder')).deleteSync(recursive: true);
    write(dir, '.git/info/exclude', 'folder\n');
    write(dir, 'folder', 'only here\n');
    expect(refusal(await ops.selectDiscard(repo)), contains('folder'));
    expect(read(dir, 'folder'), 'only here\n');
  });

  test('a file and a folder that swapped places go back', () async {
    File(p.join(dir, 'place')).deleteSync();
    write(dir, 'place/new.txt', 'only here\n');
    Directory(p.join(dir, 'folder')).deleteSync(recursive: true);
    write(dir, 'folder', 'only here\n');
    final before = await stateOf(dir);
    final selection = ok(await ops.selectDiscard(repo));
    final result = await service.checkout(repo, 'other', discard: selection);
    expect(result.outcome, ActionOutcome.success, reason: result.message);
    expect(await status(), isEmpty);
    expect(read(dir, 'place'), 'a file\n');
    expect(read(dir, 'folder/kept.txt'), 'one\n');
    final point = ok(await points.list(repo)).single;
    ok(await points.restore(repo, point.id));
    expect(await stateOf(dir), before);
  });

  test('a changed submodule and a nested repository are named', () async {
    final inner = await RepoFixture.withLinearHistory(1);
    addTearDown(inner.dispose);
    await git(dir, [
      '-c',
      'protocol.file.allow=always',
      'submodule',
      'add',
      '-q',
      inner.path,
      'sub',
    ]);
    await git(dir, ['commit', '-q', '-m', 'submodule']);
    expect(ok(await ops.undiscardablePaths(repo)), isEmpty);
    write(dir, 'sub/file_0.txt', 'changed inside\n');
    await git(dir, ['init', '-q', 'nested']);
    await identify(p.join(dir, 'nested'));
    await commit(p.join(dir, 'nested'), {'a.txt': 'a\n'});
    expect(ok(await ops.undiscardablePaths(repo)), ['nested/', 'sub']);
    final message = refusal(await ops.selectDiscard(repo));
    expect(message, allOf(contains('nested/'), contains('sub')));
    expect(read(dir, 'sub/file_0.txt'), 'changed inside\n');
  });

  test('a merge in progress is refused before anything is lost', () async {
    await commit(dir, {'both.txt': 'ours\n'});
    await git(dir, ['checkout', '-q', 'other']);
    await commit(dir, {'both.txt': 'theirs\n'});
    await expectLater(git(dir, ['merge', 'master']), throwsStateError);
    expect(refusal(await ops.selectDiscard(repo)), contains('in progress'));
  });

  test('a failed step stops the checkout and names the point', () async {
    await dirty();
    final before = await stateOf(dir);
    final selection = ok(await ops.selectDiscard(repo));
    runner.failing = 'restore';
    final result = await service.checkout(repo, 'other', discard: selection);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('disk full'));
    expect(await branch(), 'master');
    expect(exists(dir, 'added.txt'), isFalse, reason: 'the first step ran');
    ok(await points.restore(repo, result.restorePoint!));
    expect(await stateOf(dir), before);
  });

  test('a checkout never replaces an ignored file', () async {
    await git(dir, ['checkout', '-q', 'other']);
    await git(dir, ['config', 'remote.origin.url', '.']);
    write(dir, 'env.ignored', 'theirs\n');
    await git(dir, ['add', '-f', 'env.ignored']);
    final theirs = await commit(dir, {});
    await git(dir, ['tag', 'v1']);
    await git(dir, ['update-ref', 'refs/remotes/origin/far', theirs]);
    await git(dir, ['checkout', '-q', 'master']);
    write(dir, 'env.ignored', 'mine\n');
    write(dir, 'unstaged.txt', 'unstaged\n');
    final before = await stateOf(dir);
    final selection = ok(await ops.selectDiscard(repo));

    for (final attempt in [
      () => service.checkout(repo, 'other', discard: selection),
      () => service.checkout(
        repo,
        'refs/tags/v1',
        detach: true,
        discard: selection,
      ),
      () => service.checkoutTrack(repo, 'origin/far', discard: selection),
    ]) {
      final result = await attempt();
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('env.ignored'));
      expect(read(dir, 'env.ignored'), 'mine\n');
      expect(await branch(), 'master');
      // The discard was done, so it has to be offered back.
      ok(await points.restore(repo, result.restorePoint!));
      expect(await stateOf(dir), before);
    }
    expect(
      refusal(
        await ops.createBranch(
          repo,
          'new',
          at: CommitSha(theirs),
          checkout: true,
        ),
      ),
      contains('env.ignored'),
    );
    expect(read(dir, 'env.ignored'), 'mine\n');
  });
}
