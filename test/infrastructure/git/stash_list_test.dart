@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_stash_safety_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

/// Runs [before] once, right before git gets a command that matches [when].
final class _Meanwhile extends GitProcessRunner {
  _Meanwhile(this.when, this.before);
  final bool Function(List<String> args) when;
  Future<void> Function()? before;

  @override
  Future<String> run(
    String workingDir,
    List<String> args, {
    Duration? timeout,
    Future<void>? cancel,
  }) async {
    if (before case final action? when when(args)) {
      before = null;
      await action();
    }
    return super.run(workingDir, args, timeout: timeout, cancel: cancel);
  }
}

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;
  final writes = GitCliWriteOperations();

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(3);
    dir = fixture.path;
    repo = RepoLocation(const RepoId('test'), dir, 'test');
    await git(dir, ['config', 'core.autocrlf', 'false']);
  });
  tearDown(() => fixture.dispose());

  Future<void> stash(int file, String message) async {
    write(dir, 'file_$file.txt', '$message\n');
    await git(dir, ['stash', 'push', '-q', '-m', message]);
  }

  Future<List<String>> messages() async => [
    for (final line in (await git(dir, [
      'stash',
      'list',
      '--format=%gs',
    ])).trim().split('\n'))
      if (line.isNotEmpty) line.replaceFirst('On master: ', ''),
  ];

  String refusal<T>(GitResult<T> result) => switch (result) {
    GitFailure(:final message) => message,
    GitSuccess() => throw TestFailure('expected a refusal'),
  };

  test(
    'apply, pop and drop follow the stash shown, not its position',
    () async {
      await stash(0, 'first');
      await stash(1, 'second');
      final first = await stashAt(dir, 1);
      final second = await stashAt(dir);
      await stash(2, 'from elsewhere');

      expect(await writes.stashApply(repo, second), isA<GitSuccess<void>>());
      expect(read(dir, 'file_1.txt'), 'second\n');
      await git(dir, ['checkout', '-q', '--', '.']);

      expect(await writes.stashPop(repo, first), isA<GitSuccess<void>>());
      expect(read(dir, 'file_0.txt'), 'first\n');
      expect(await messages(), ['from elsewhere', 'second']);
      expect(await writes.stashDrop(repo, second), isA<GitSuccess<void>>());
      expect(await messages(), ['from elsewhere']);

      await git(dir, ['checkout', '-q', '--', '.']);
      final before = await stateOf(dir);
      expect(
        refusal(await writes.stashDrop(repo, second)),
        contains('no longer'),
      );
      expect(
        refusal(await writes.stashPop(repo, second)),
        contains('no longer'),
      );
      expect(await stateOf(dir), before);
    },
  );

  test('the same stash stored twice: the one shown, or a refusal', () async {
    await stash(0, 'mine');
    final mine = await stashAt(dir);
    await stash(1, 'between');
    await git(dir, ['stash', 'store', '-m', 'again', mine.sha.value]);
    // Shown at 0 before, and it still is that commit there.
    expect(await writes.stashDrop(repo, mine), isA<GitSuccess<void>>());
    expect(await messages(), ['between', 'mine']);

    await git(dir, ['stash', 'store', '-m', 'again', mine.sha.value]);
    await stash(2, 'on top');
    expect(
      refusal(await writes.stashDrop(repo, mine)),
      contains('more than once'),
    );
    expect(await messages(), ['on top', 'again', 'between', 'mine']);
  });

  test('a list changed during the drop is reported and restorable', () async {
    await stash(0, 'mine');
    await stash(1, 'other');
    final other = await stashAt(dir);
    final points = GitCliRestorePoints();
    final runner = _Meanwhile(
      (args) => args.first == 'stash' && args[1] == 'drop',
      () => git(dir, ['stash', 'drop', '-q', 'stash@{0}']),
    );
    final result = await points.protect(
      repo,
      'Drop stash',
      const RestoreWriteSet.stashDrop(),
      () => GitCliWriteOperations(runner: runner).stashDrop(repo, other),
    );
    expect(refusal(result), contains('restore point'));
    expect(await messages(), isEmpty);
    final id = switch (await points.list(repo)) {
      GitSuccess(:final value) => value.single.id,
      GitFailure(:final message) => fail(message),
    };
    expect(await points.restore(repo, id), isA<GitSuccess<String>>());
    expect(await messages(), ['other', 'mine']);
  });

  test('applying over local edits keeps a stash added meanwhile', () async {
    await stash(0, 'target');
    final target = await stashAt(dir);
    write(dir, 'file_0.txt', 'content 0\nlocal\n');
    write(dir, 'file_1.txt', 'local edit\n');
    final other = p.join(dir, 'file_1.txt');
    final runner = _Meanwhile(
      (args) => args.first == 'stash' && args[1] == 'apply',
      () => git(dir, [
        'stash',
        'store',
        '-m',
        'from elsewhere',
        target.sha.value,
      ]),
    );
    write(dir, 'file_0.txt', 'content 0\n');
    final result = await GitCliStashSafetyOperations(
      runner: runner,
    ).applyPreservingLocal(repo, target, pop: false);
    expect(result, isA<GitSuccess<StashRestoreResult>>());
    expect(read(dir, 'file_0.txt'), 'target\n');
    expect(read(dir, p.relative(other, from: dir)), 'local edit\n');
    expect(await messages(), ['from elsewhere', 'target']);
  });
}
