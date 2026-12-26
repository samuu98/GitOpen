@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';

import '../../_helpers/branch_deletion.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/history_state.dart';
import '../../_helpers/remote_sandbox.dart';

T ok<T>(GitResult<T> result) => switch (result) {
  GitSuccess(:final value) => value,
  GitFailure(:final message) => throw TestFailure(message),
};

void main() {
  late RemoteSandbox box;
  late String base;

  setUp(() async {
    box = await RemoteSandbox.create();
    base = await sha(box.dir, 'HEAD');
    write(box.dir, 'file_0.txt', 'stashed\n');
    await git(box.dir, ['stash', 'push', '-q']);
  });
  tearDown(() => box.dispose());

  test('no setting changes how the status is read', () async {
    await commit(box.dir, {'old name.txt': 'a\nb\nc\n', 'gone.txt': '1\n'});
    await git(box.dir, ['mv', 'old name.txt', 'new name.txt']);
    await git(box.dir, ['rm', '-q', 'gone.txt']);
    write(box.dir, 'file_0.txt', 'mine\n');
    write(box.dir, 'à/untracked.txt', 'mine\n');
    Future<Map<String, String>> read() async => {
      for (final MapEntry(:key, :value) in (await WorktreeSnapshotReader(
        box.runner,
      ).status(box.dir, null)).entries)
        key: value.index,
    };
    final plain = await read();
    expect(plain, {
      'old name.txt': 'D',
      'new name.txt': 'A',
      'gone.txt': 'D',
      'file_0.txt': '.',
      'à/untracked.txt': '?',
    });
    for (final (name, value) in [
      ('status.showStash', 'true'),
      ('status.branch', 'true'),
      ('status.aheadBehind', 'true'),
      ('status.short', 'true'),
      ('status.relativePaths', 'false'),
      ('status.showUntrackedFiles', 'no'),
      ('status.renames', 'copies'),
      ('status.submoduleSummary', 'true'),
      ('status.displayCommentPrefix', 'true'),
      ('column.ui', 'always'),
      ('color.ui', 'always'),
      ('core.quotePath', 'false'),
      ('diff.ignoreSubmodules', 'all'),
    ]) {
      await git(box.dir, ['config', name, value]);
      expect(await read(), plain, reason: name);
      await git(box.dir, ['config', '--unset', name]);
    }
  });

  test('every action works with status.showStash and a stash', () async {
    final dir = box.dir;
    await git(dir, ['config', 'status.showStash', 'true']);
    void done(ActionResult result) =>
        expect(result.outcome, ActionOutcome.success, reason: result.message);

    write(dir, 'file_0.txt', 'mine\n');
    expect(ok(await box.ops.undiscardablePaths(box.repo)), isEmpty);
    ok(
      await box.points.protect(
        box.repo,
        'Discard',
        const RestoreWriteSet.files(['file_0.txt']),
        () => box.ops.discardChanges(box.repo, ['file_0.txt']),
      ),
    );
    expect(read(dir, 'file_0.txt'), 'content 0\n');

    await box.onServer('refs/heads/master', base, {'new.txt': '1\n'});
    done(
      await box.service.pull(
        box.repo,
        PullStrategy.merge,
        prompt: NoPrompt(),
        progress: box.sink,
      ),
    );
    await git(dir, ['branch', 'other', base]);
    done(await box.service.checkout(box.repo, 'other'));
    await commit(dir, {'own.txt': '1\n'});
    done(
      await box.service.rebase(
        box.repo,
        'refs/heads/master',
        await historyOf(box.repo),
      ),
    );
    for (final mode in [ResetMode.mixed, ResetMode.hard]) {
      done(
        await box.service.reset(
          box.repo,
          CommitSha(base),
          mode,
          await historyOf(box.repo),
        ),
      );
    }

    final tree = '$dir-side';
    await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
    write(tree, 'file_0.txt', 'mine\n');
    final flow = BranchDeletionFlow(
      inspector: GitCliBranchDeletionInspector(),
      write: box.ops,
      restorePoints: box.points,
    );
    final results = await flow.deleteMany(box.repo, [
      await requestFor(
        flow,
        box.repo,
        'side',
        removeWorktree: true,
        forceWorktree: true,
      ),
    ]);
    expect(results.single.error, isNull);
    expect(exists(tree, '.'), isFalse);
  });
}
