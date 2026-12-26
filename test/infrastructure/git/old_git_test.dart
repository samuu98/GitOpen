@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/history_state.dart';
import '../../_helpers/old_git.dart';
import '../../_helpers/repo_fixture.dart';

T ok<T>(GitResult<T> result) => switch (result) {
  GitSuccess(:final value) => value,
  GitFailure(:final message) => throw TestFailure(message),
};

/// What must work with git 2.30, the oldest version these options allow for.
void main() {
  late RepoFixture fixture;
  late Directory parent;
  late String dir;
  late RepoLocation repo;
  final old = OldGitRunner();

  RepoLocation at(String path) =>
      RepoLocation(const RepoId('old'), path, 'old');

  setUp(() async {
    fixture = await RepoFixture.withRebaseHistory();
    parent = Directory(
      Directory.systemTemp
          .createTempSync('gitopen-old-')
          .resolveSymbolicLinksSync(),
    );
    dir = p.normalize(fixture.path);
    repo = at(dir);
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await git(dir, ['config', 'gc.auto', '0']);
  });

  tearDown(() async {
    await fixture.dispose();
    try {
      parent.deleteSync(recursive: true);
    } on FileSystemException {
      // Best effort: Windows can still hold a file.
    }
  });

  test('worktrees are listed as with a recent one', () async {
    final side = p.join(parent.path, 'side à');
    final loose = p.join(parent.path, 'loose');
    await git(dir, ['worktree', 'add', '-q', '-b', 'side', side]);
    await git(dir, ['worktree', 'lock', '--reason', 'on a disk', side]);
    await git(dir, ['worktree', 'add', '-q', '--detach', loose]);

    final recent = await GitCliRefReader(GitProcessRunner()).getWorktrees(repo);
    expect(recent, hasLength(3));
    expect(await GitCliRefReader(old).getWorktrees(repo), recent);
  });

  test('another failure of the worktree list is not hidden', () async {
    await expectLater(
      GitCliRefReader(old).getWorktrees(at(parent.path)),
      throwsA(isA<GitProcessException>()),
    );
  });

  test('the preview of a stash has its new files', () async {
    Future<List<String>> shown(GitProcessRunner runner) async => [
      for (final file in (await GitCliFileReader(
        runner,
      ).getStashDiff(repo, (await stashAt(dir)).sha)).files)
        '${file.path} +${file.linesAdded} -${file.linesDeleted}',
    ];
    // Neither setting is about what a stash has.
    await git(dir, ['config', 'log.showRoot', 'false']);
    await git(dir, ['config', 'log.diffMerges', 'off']);
    write(dir, 'new à.txt', 'only\nhere\n');
    await git(dir, ['stash', 'push', '-q', '-u']);
    for (final runner in [GitProcessRunner(), old]) {
      expect(await shown(runner), ['new à.txt +2 -0']);
    }
    write(dir, 'new.txt', 'new\n');
    write(dir, 'c0.txt', 'changed\n');
    await git(dir, ['stash', 'push', '-q', '-u']);
    for (final runner in [GitProcessRunner(), old]) {
      expect(await shown(runner), [startsWith('c0.txt'), 'new.txt +1 -0']);
    }
    write(dir, 'c0.txt', 'changed again\n');
    await git(dir, ['stash', 'push', '-q']);
    expect(await shown(old), [startsWith('c0.txt')]);
    await expectLater(
      GitCliFileReader(old).getStashDiff(repo, CommitSha('0' * 40)),
      throwsA(isA<GitProcessException>()),
    );
  });

  test('an alias HEAD is on is still found', () async {
    final branch = (await git(dir, ['symbolic-ref', 'HEAD'])).trim();
    await git(dir, ['symbolic-ref', 'refs/heads/alias', branch]);
    await git(dir, ['symbolic-ref', 'HEAD', 'refs/heads/alias']);
    final reader = WorktreeSnapshotReader(old);
    expect(
      await reader.branchUse(dir, 'alias'),
      'Checked out in the main worktree',
    );
    await git(dir, ['symbolic-ref', 'HEAD', branch]);
    expect(await reader.branchUse(dir, 'alias'), isNull);
  });

  test('scripted rebases run and move no other branch', () async {
    final [base, first, second, third] = fixture.rebaseShas;
    await git(dir, ['config', 'rebase.updateRefs', 'true']);
    await git(dir, ['branch', 'other', second]);
    final ops = GitCliWriteOperations(runner: old);

    final reworded = ok(
      await ops.rewordCommit(
        repo,
        CommitSha(first),
        'reworded',
        await historyOf(repo),
      ),
    );
    expect(reworded, isA<RebaseApplied>());
    final edited = CommitSha(await sha(dir, 'HEAD~1'));
    expect(
      ok(await ops.editAtCommit(repo, edited, await historyOf(repo))),
      isA<RebaseStoppedForEdit>(),
    );
    ok(await ops.rebaseContinue(repo));
    final start = await startFrom(repo, base);
    final planned = await ops.interactiveRebase(repo, start, [
      for (final commit in start.commits)
        RebaseTodoEntry(
          commit,
          commit == start.commits.last
              ? RebaseTodoAction.drop
              : RebaseTodoAction.pick,
        ),
    ]);
    expect(ok(planned), isA<RebaseApplied>());

    expect(
      await git(dir, ['log', '--format=%s']),
      'c2\nreworded\nc0 base\n',
    );
    expect(await sha(dir, 'other'), second);
    expect(third, isNot(await sha(dir, 'HEAD')));
  });

  for (final linked in [false, true]) {
    test('restore points work, linked worktree: $linked', () async {
      final tree = linked ? p.join(parent.path, 'side') : dir;
      if (linked) {
        await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
      }
      write(tree, 'c0.txt', 'stashed\n');
      write(tree, 'new.txt', 'only in the stash\n');
      await git(tree, ['stash', 'push', '-q', '-u']);
      final stash = CommitSha(await sha(tree, 'stash@{0}'));
      write(tree, 'c1.txt', 'mine\n');
      final before = await stateOf(tree);

      final points = GitCliRestorePoints(runner: old);
      final id = ok(
        await points.capture(
          at(tree),
          'Apply stash',
          RestoreWriteSet.stashApply(stash),
        ),
      ).id!;
      await git(tree, ['stash', 'apply', '-q']);
      expect(read(tree, 'new.txt'), 'only in the stash\n');
      await points.complete(at(tree), id);
      ok(await points.restore(at(tree), id));
      expect(await stateOf(tree), before);
      expect(exists(dir, '.git/gitopen/undo.git'), isTrue);
    });
  }
}
