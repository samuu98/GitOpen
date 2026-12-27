// Each test runs some thirty git processes.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/waiting_point.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

final class _NoPrompt implements AuthPrompt {
  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async => null;
}

final class _NullSink implements ProgressSink {
  @override
  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
  }) => 'op';

  @override
  void progress(String id, double? fraction, String phase) {}

  @override
  void success(String id) {}

  @override
  void failure(String id, String message) {}
}

/// Cannot save anything.
final class _FullDisk implements RestorePoints {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<GitResult<RestoreCapture>> capture(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes, {
    List<String> acceptUncovered = const [],
  }) async => const GitFailure(GitErrorKind.other, 'No space left on device');
}

/// Lets [meanwhile] happen right after the stash is made.
final class _SlowStash implements GitWriteOperations {
  _SlowStash(this.meanwhile);
  final Future<void> Function() meanwhile;

  @override
  Future<GitResult<void>> stashSave(
    RepoLocation r,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) async {
    final result = await GitCliWriteOperations().stashSave(r, message);
    await meanwhile();
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

GitActionsService _app(RestorePoints points) => GitActionsService(
  write: GitCliWriteOperations(points: points),
  restorePoints: points,
  resolveProfile: (_) async => null,
  errorText: (e) => '$e',
);

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;
  late GitCliRestorePoints points;
  late GitActionsService app;

  Future<void> commit(String path, String content, [String? message]) async {
    write(dir, path, content);
    await git(dir, ['add', '-A']);
    await git(dir, ['commit', '-qm', message ?? 'Change $path']);
  }

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('gitopen-undo-')
          .resolveSymbolicLinksSync(),
    );
    dir = p.join(root.path, 'work');
    Directory(dir).createSync();
    await git(dir, ['init', '-q', '-b', 'main']);
    await identify(dir);
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await git(dir, ['config', 'commit.gpgsign', 'false']);
    await commit('a.txt', 'one\n');
    await git(dir, ['switch', '-qc', 'feature']);
    await commit('b.txt', 'theirs\n');
    await git(dir, ['switch', '-q', 'main']);
    repo = RepoLocation(const RepoId('work'), dir, 'work');
    points = GitCliRestorePoints();
    app = _app(points);
  });
  tearDown(() => root.deleteSync(recursive: true));

  /// Everything the user has, without what the app keeps for itself.
  Future<String> state() async {
    final refs = await git(dir, [
      'for-each-ref',
      '--exclude=refs/gitopen/',
      '--format=%(refname) %(objectname) %(upstream)',
    ]);
    final head = File(p.join(dir, '.git', 'HEAD')).readAsStringSync();
    final merging = File(p.join(dir, '.git', 'MERGE_HEAD')).existsSync();
    final status = await git(dir, ['status', '--porcelain', '-uall']);
    final stashes = await git(dir, ['stash', 'list', '--format=%H %gs']);
    return [refs, head, 'merging $merging', status, stashes].join('---\n');
  }

  /// Runs [action], undoes it by its own point and does it again.
  Future<UndoPlan> undoAndRedo(
    Future<Object?> Function() action, {
    String? named,
  }) async {
    final before = await state();
    final record = ActionRecord();
    await record.record(action);
    final after = await state();
    expect(after, isNot(before), reason: 'the action did nothing');
    expect(record.point, isNotNull, reason: 'no restore point');
    if (named != null) expect(record.action, named);
    final plan = switch (await app.undoPlan(repo, record.point!)) {
      GitSuccess(:final value) => value,
      GitFailure(:final message) => throw TestFailure(message),
    };

    final undo = ActionRecord();
    final undone = await undo.record(
      () => app.restorePoint(repo, record.point!),
    );
    expect(undone.message, isNull);
    expect(await state(), before);
    expect(undo.action, 'Undo ${record.action}');

    final redo = ActionRecord();
    final again = await redo.record(() => app.restorePoint(repo, undo.point!));
    expect(again.message, isNull);
    expect(await state(), after);
    expect(redo.action, 'Redo ${record.action}');
    return plan;
  }

  group('can be undone and done again:', () {
    test('a fast-forward merge', () async {
      await undoAndRedo(
        () => app.merge(repo, 'feature', MergeStrategy.defaultStrategy),
        named: 'Merge feature',
      );
    });

    for (final strategy in [
      MergeStrategy.noFF,
      MergeStrategy.squash,
      MergeStrategy.noCommit,
    ]) {
      test('a merge with ${strategy.name}', () async {
        await commit('c.txt', 'ours\n');
        write(dir, 'mine.txt', 'not committed\n');
        await undoAndRedo(() => app.merge(repo, 'feature', strategy));
      });
    }

    /// [start] stops at a conflict, which offers no undo; the end does, of
    /// all of it, also after a restart of the app.
    Future<void> undoWhole(
      Future<ActionResult> Function() start,
      InProgressOp op, {
      Future<void> Function()? solve,
      OperationStep end = OperationStep.resume,
    }) async {
      final before = await state();
      final record = ActionRecord();
      final stopped = await record.record(start);
      expect(stopped.outcome, ActionOutcome.conflict, reason: stopped.message);
      expect(record.point, isNull);

      points = GitCliRestorePoints();
      app = _app(points);
      expect((await points.waiting(repo))!.action, record.action);
      await (solve ??
          () async {
            write(dir, 'b.txt', 'both\n');
            await git(dir, ['add', 'b.txt']);
          })();
      final last = ActionRecord();
      final ended = await last.record(
        () => app.operationStep(repo, StoppedOperation(op: op), end),
      );
      expect(ended.outcome, ActionOutcome.success, reason: ended.message);
      expect(await points.waiting(repo), isNull);
      final after = await state();

      final undo = ActionRecord();
      final undone = await undo.record(
        () => app.restorePoint(repo, last.point!),
      );
      expect(undone.message, isNull);
      expect(await state(), before);
      expect(undo.action, 'Undo ${record.action}');
      final again = await app.restorePoint(repo, undo.point!);
      expect(again.message, isNull);
      expect(await state(), after);
    }

    test('a merge with a conflict', () async {
      await commit('b.txt', 'ours\n');
      await undoWhole(
        () => app.merge(repo, 'feature', MergeStrategy.defaultStrategy),
        InProgressOp.merge,
      );
    });

    test('a merge with a conflict, and what was added to it', () async {
      await commit('b.txt', 'ours\n');
      await commit('own.txt', 'own\n');
      write(dir, 'a.txt', 'not committed\n');
      write(dir, 'new.txt', 'not tracked\n');
      write(dir, 'left.txt', 'left alone\n');
      write(dir, 'own.txt', 'left alone\n');
      await undoWhole(
        () => app.merge(repo, 'feature', MergeStrategy.defaultStrategy),
        InProgressOp.merge,
        solve: () async {
          write(dir, 'b.txt', 'both\n');
          await git(dir, ['add', 'a.txt', 'b.txt', 'new.txt']);
        },
      );
      await app.restorePoint(
        repo,
        (await points.list(repo) as GitSuccess<List<RestorePoint>>)
            .value
            .first
            .id,
      );
      expect(read(dir, 'a.txt'), 'not committed\n');
      expect(read(dir, 'new.txt'), 'not tracked\n');
      expect(read(dir, 'left.txt'), 'left alone\n');
    });

    test('a cherry-pick with a conflict', () async {
      await commit('b.txt', 'ours\n');
      final theirs = CommitSha(await sha(dir, 'feature'));
      await undoWhole(
        () => app.cherryPick(repo, theirs),
        InProgressOp.cherryPick,
      );
    });

    test('a revert with a conflict', () async {
      await commit('b.txt', 'one\n');
      await commit('b.txt', 'two\n');
      final old = CommitSha(await sha(dir, 'HEAD~1'));
      await undoWhole(() => app.revert(repo, old), InProgressOp.revert);
    });

    for (final end in [OperationStep.resume, OperationStep.skip]) {
      test('a rebase with a conflict that ends with ${end.name}', () async {
        await commit('b.txt', 'ours\n');
        await commit('c.txt', 'more\n');
        final history = await GitCliReadOperations().getHistory(repo);
        await undoWhole(
          () => app.rebase(repo, 'feature', history),
          InProgressOp.rebase,
          end: end,
        );
      });
    }

    test('the abort of a merge, which then goes on', () async {
      await commit('b.txt', 'ours\n');
      final before = await state();
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      const stopped = StoppedOperation(op: InProgressOp.merge);
      final abort = ActionRecord();
      await abort.record(
        () => app.operationStep(repo, stopped, OperationStep.abort),
      );
      expect(abort.action, 'Abort merge');
      expect(await state(), before);
      await app.restorePoint(repo, abort.point!);
      expect(await points.waiting(repo), isNotNull);
      write(dir, 'b.txt', 'both\n');
      await git(dir, ['add', 'b.txt']);
      final end = ActionRecord();
      await end.record(
        () => app.operationStep(repo, stopped, OperationStep.resume),
      );
      expect((await app.restorePoint(repo, end.point!)).message, isNull);
      expect(await state(), before);
    });

    test('the end of a merge started in a terminal', () async {
      await commit('b.txt', 'ours\n');
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      await git(dir, ['reset', '-q', '--merge']);
      await commit('c.txt', 'later\n');
      await Process.run('git', ['merge', 'feature'], workingDirectory: dir);
      expect(await points.waiting(repo), isNull);
      write(dir, 'b.txt', 'both\n');
      await git(dir, ['add', 'b.txt']);
      await undoAndRedo(
        () => app.operationStep(
          repo,
          const StoppedOperation(op: InProgressOp.merge),
          OperationStep.resume,
        ),
        named: 'Continue merge',
      );
    });

    test('a stash that did not fit, at any time', () async {
      await commit('c.txt', 'c\n');
      write(dir, 'a.txt', 'mine\n');
      write(dir, 'c.txt', 'mine\n');
      await git(dir, ['stash', 'push', '-q', '-m', 'mine']);
      await commit('a.txt', 'two\n');
      await commit('c.txt', 'two\n');
      final stash = Stash(
        index: 0,
        sha: CommitSha(await sha(dir, 'stash@{0}')),
        message: 'mine',
        createdAt: DateTime(2026),
      );
      final before = await state();
      Future<String> apply() async {
        final record = ActionRecord();
        await record.record(() => app.stashApply(repo, stash));
        expect(await state(), isNot(before));
        return record.point!;
      }

      Future<void> solve(String path) async {
        write(dir, path, 'both\n');
        await git(dir, ['add', path]);
        await points.settle(repo);
      }

      // With one of the two solved.
      var point = await apply();
      await solve('a.txt');
      expect((await app.restorePoint(repo, point)).message, isNull);
      expect(await state(), before);

      point = await apply();
      await solve('a.txt');
      await solve('c.txt');
      final after = await state();
      final undo = ActionRecord();
      final undone = await undo.record(() => app.restorePoint(repo, point));
      expect(undone.message, isNull);
      expect(await state(), before);
      await app.restorePoint(repo, undo.point!);
      expect(await state(), after);
    });

    test('a cherry-pick and a revert', () async {
      await commit('c.txt', 'ours\n');
      final theirs = CommitSha(await sha(dir, 'feature'));
      await undoAndRedo(() => app.cherryPick(repo, theirs));
      await undoAndRedo(() => app.revert(repo, theirs));
    });

    test('a commit, whose changes are staged again', () async {
      write(dir, 'new.txt', 'new\n');
      write(dir, 'a.txt', 'two\n');
      await git(dir, ['add', 'new.txt', 'a.txt']);
      write(dir, 'a.txt', 'three\n');
      final plan = await undoAndRedo(
        () => GitCliWriteOperations(points: points).commit(
          repo,
          const CommitRequest(message: 'Add new\n\nWith a body'),
        ),
        named: 'Commit "Add new"',
      );
      expect(plan.message, 'Add new\n\nWith a body');
      expect(plan.sentTo, isNull);
    });

    test('an amend', () async {
      await undoAndRedo(
        () => GitCliWriteOperations(points: points).commit(
          repo,
          const CommitRequest(message: 'Said better', amend: true),
        ),
        named: 'Amend "Said better"',
      );
    });

    test('a switch, with changes that stay', () async {
      write(dir, 'a.txt', 'changed\n');
      await undoAndRedo(() => app.checkout(repo, 'feature'));
    });

    test('what is done to branches and tags', () async {
      await undoAndRedo(() => app.createBranch(repo, 'next'));
      await undoAndRedo(() => app.createBranch(repo, 'now', checkout: true));
      await undoAndRedo(() => app.renameBranch(repo, 'now', 'later'));
      await undoAndRedo(() => app.renameBranch(repo, 'next', 'next/one'));
      await undoAndRedo(() => app.setUpstream(repo, 'later', 'main'));
      await undoAndRedo(() => app.createTag(repo, 'light'));
      await undoAndRedo(() => app.createTag(repo, 'noted', message: 'Why'));
      await undoAndRedo(() => app.deleteTag(repo, 'noted'));
    });

    test('an empty stash offers no undo and leaves new files here', () async {
      write(dir, 'new.txt', 'mine\n');
      final record = ActionRecord();
      final result = await record.record(() => app.stashSave(repo, 'later'));
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('Nothing was stashed'));
      expect(record.point, isNull);
      expect(read(dir, 'new.txt'), 'mine\n');
    });

    test('a saved stash', () async {
      write(dir, 'a.txt', 'changed\n');
      write(dir, 'new.txt', 'untracked\n');
      await undoAndRedo(
        () => app.stashSave(repo, 'later', includeUntracked: true),
        named: 'Stash "later"',
      );
    });

    test('a pull', () async {
      final server = p.join(root.path, 'server.git');
      await git(root.path, ['clone', '-q', '--bare', dir, server]);
      await git(dir, ['remote', 'add', 'origin', server]);
      await git(dir, ['fetch', '-q']);
      await git(dir, ['branch', '-qu', 'origin/main']);
      final other = p.join(root.path, 'other');
      await git(root.path, ['clone', '-q', server, other]);
      await identify(other);
      write(other, 'c.txt', 'pushed\n');
      await git(other, ['add', '-A']);
      await git(other, ['commit', '-qm', 'Pushed']);
      await git(other, ['push', '-q']);
      final record = ActionRecord();
      await record.record(
        () => app.pull(
          repo,
          PullStrategy.ffOnly,
          prompt: _NoPrompt(),
          progress: _NullSink(),
        ),
      );
      expect(File(p.join(dir, 'c.txt')).existsSync(), isTrue);
      expect(record.point, isNotNull);
      // What came from the server is not an action of the user on it.
      final plan = await app.undoPlan(repo, record.point!);
      expect((plan as GitSuccess<UndoPlan>).value.sentTo, isNull);
      final undone = await app.restorePoint(repo, record.point!);
      expect(undone.message, isNull);
      expect(File(p.join(dir, 'c.txt')).existsSync(), isFalse);
      expect(await sha(dir, 'main'), isNot(await sha(dir, 'origin/main')));
    });
  });

  test('undo of a stash keeps the one another folder made meanwhile', () async {
    final linked = p.join(root.path, 'linked');
    await git(dir, ['worktree', 'add', '-q', '-b', 'linked', linked]);
    write(linked, 'a.txt', 'theirs\n');
    write(dir, 'a.txt', 'mine\n');
    final slow = GitActionsService(
      write: _SlowStash(
        () => git(linked, ['stash', 'push', '-q', '-m', 'theirs']),
      ),
      restorePoints: points,
      resolveProfile: (_) async => null,
      errorText: (e) => '$e',
    );
    final record = ActionRecord();
    await record.record(() => slow.stashSave(repo, 'mine'));
    Future<String> stashes() => git(dir, ['stash', 'list', '--format=%gs']);
    expect(await stashes(), 'On linked: theirs\nOn main: mine\n');

    final undo = ActionRecord();
    await undo.record(() => app.restorePoint(repo, record.point!));
    expect(await stashes(), 'On linked: theirs\n');
    expect(read(dir, 'a.txt'), 'mine\n');

    final redo = ActionRecord();
    await redo.record(() => app.restorePoint(repo, undo.point!));
    expect(await stashes(), 'On main: mine\nOn linked: theirs\n');
    await app.restorePoint(repo, redo.point!);
    expect(await stashes(), 'On linked: theirs\n');
  });

  test(
    'a dropped stash and one brought back are undone and done again',
    () async {
      write(dir, 'a.txt', 'mine\n');
      await git(dir, ['stash', 'push', '-q', '-m', 'mine']);
      final sha = (await git(dir, ['rev-parse', 'stash@{0}'])).trim();
      final before = await state();
      await undoAndRedo(
        () => app.stashDrop(
          repo,
          Stash(
            index: 0,
            sha: CommitSha(sha),
            message: 'mine',
            createdAt: DateTime(2026),
          ),
        ),
      );
      await undoAndRedo(
        () => points.protect(
          repo,
          'Bring back',
          const RestoreWriteSet.stashDrop(),
          () async {
            await git(dir, ['stash', 'store', '-m', 'On main: mine', sha]);
            return const GitSuccess<void>(null);
          },
        ),
      );
      expect(await state(), before);
    },
  );

  test('an action that changes nothing takes no point', () async {
    await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
    final record = ActionRecord();
    await record.record(
      () => app.merge(repo, 'feature', MergeStrategy.defaultStrategy),
    );
    expect(record.point, isNull);
  });

  test('without a point, what loses nothing runs anyway', () async {
    app = _app(_FullDisk());
    final record = ActionRecord();
    final result = await record.record(() => app.createBranch(repo, 'next'));
    expect(result.outcome, ActionOutcome.success);
    expect(await sha(dir, 'next'), await sha(dir, 'main'));
    expect(record.point, isNull);
  });

  test('names what changed since, and touches nothing', () async {
    final record = ActionRecord();
    await record.record(() => app.createBranch(repo, 'next'));
    await git(dir, ['branch', '-qf', 'next', 'feature']);
    final before = await state();
    final result = await app.restorePoint(repo, record.point!);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('next'));
    expect(await state(), before);
  });

  group('a branch in use is not taken away by', () {
    late String linked;
    setUp(() => linked = p.join(root.path, 'linked'));

    Future<String> pointOf(Future<Object?> Function() action) async {
      final record = ActionRecord();
      await record.record(action);
      return record.point!;
    }

    /// Restoring [point] is refused with the name of [branch] and [where].
    Future<void> isRefused(String point, String branch, String where) async {
      Future<List<String>> everything() async => [
        await state(),
        await git(dir, ['worktree', 'list', '--porcelain']),
      ];
      final before = await everything();
      final result = await app.restorePoint(repo, point);
      expect(result.outcome, ActionOutcome.failed);
      expect(
        result.message?.replaceAll(r'\', '/'),
        allOf(contains('"$branch"'), contains(where.replaceAll(r'\', '/'))),
      );
      expect(await everything(), before);
    }

    test('the undo of its creation', () async {
      final made = await pointOf(() => app.createBranch(repo, 'next'));
      await git(dir, ['switch', '-q', 'next']);
      await isRefused(made, 'next', 'main worktree');

      final old = CommitSha(await sha(dir, 'feature'));
      final back = await pointOf(() => app.createBranch(repo, 'back', at: old));
      await app.checkout(repo, 'back');
      await isRefused(back, 'back', 'main worktree');

      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['worktree', 'add', '-q', linked, 'back']);
      await isRefused(back, 'back', linked);
      expect((await app.restorePoint(repo, made)).message, isNull);
    });

    test('the undo of its creation, during a rebase of it', () async {
      final made = await pointOf(() => app.createBranch(repo, 'next'));
      await git(dir, ['worktree', 'add', '-q', linked, 'next']);
      write(linked, 'b.txt', 'mine\n');
      await git(linked, ['add', '-A']);
      await git(linked, ['commit', '-qm', 'Mine']);
      await expectLater(git(linked, ['rebase', 'feature']), throwsStateError);
      // Git moves a branch at the end of its rebase.
      await git(dir, ['update-ref', 'refs/heads/next', 'main']);
      await isRefused(made, 'next', linked);
    });

    test('the undo of a rename', () async {
      final renamed = await pointOf(
        () => app.renameBranch(repo, 'feature', 'topic'),
      );
      await git(dir, ['switch', '-q', 'topic']);
      await isRefused(renamed, 'topic', 'main worktree');
      await git(dir, ['switch', '-q', 'main']);

      // Git takes the HEAD of every worktree along.
      await git(dir, ['worktree', 'add', '-q', linked, 'topic']);
      final again = await pointOf(() => app.renameBranch(repo, 'topic', 'x'));
      await isRefused(again, 'x', linked);
    });

    test('the redo of its deletion', () async {
      final writer = GitCliWriteOperations();
      final tip = await sha(dir, 'feature');
      Future<String> deleted(RestoreWriteSet writes, {String? worktree}) =>
          pointOf(
            () => points.protect(
              repo,
              'Delete feature',
              writes,
              () => writer.deleteBranchAt(
                repo,
                'feature',
                tip,
                worktree: worktree,
              ),
            ),
          );
      const branch = {'refs/heads/feature'};
      final undo = await pointOf(
        () async => app.restorePoint(
          repo,
          await deleted(const RestoreWriteSet(refs: branch)),
        ),
      );
      await git(dir, ['worktree', 'add', '-q', linked, 'feature']);
      await isRefused(undo, 'feature', linked);

      // The worktree stayed, without a branch: a redo does not detach it.
      final half = await deleted(
        RestoreWriteSet(refs: branch, worktrees: [linked]),
        worktree: linked,
      );
      final whole = await pointOf(() => app.restorePoint(repo, half));
      expect(
        await git(linked, ['branch', '--show-current']),
        'feature\n',
      );
      await isRefused(whole, 'feature', linked);
    });
  });

  test('says where a commit was sent, and how to take it back', () async {
    final server = p.join(root.path, 'server.git');
    await git(root.path, ['init', '-q', '--bare', server]);
    await git(dir, ['remote', 'add', 'origin', server]);
    await git(dir, ['push', '-qu', 'origin', 'main']);
    write(dir, 'a.txt', 'two\n');
    await git(dir, ['add', '-A']);
    final record = ActionRecord();
    await record.record(
      () => GitCliWriteOperations(
        points: points,
      ).commit(repo, const CommitRequest(message: 'Sent')),
    );
    final made = await sha(dir, 'main');
    Future<UndoPlan> plan() async =>
        (await app.undoPlan(repo, record.point!) as GitSuccess<UndoPlan>).value;
    expect((await plan()).sentTo, isNull);
    // A second has to pass for git to date the push after the point.
    await git(dir, ['push', '-q']);
    final sent = await plan();
    expect(sent.sentTo, 'origin/main');
    expect(sent.revertable, CommitSha(made));
  });

  group('when an operation goes on or ends outside the app,', () {
    Future<String> gitDir() async => p.normalize(
      p.join(dir, (await git(dir, ['rev-parse', '--git-dir'])).trim()),
    );

    /// The files, the index and what git and the app keep of an operation.
    Future<Map<String, String>> everything() async {
      final own = await gitDir();
      return {
        ...bytesOf(dir),
        for (final name in ['HEAD', 'index', ...operationFiles])
          if (File(p.join(own, name)) case final file when file.existsSync())
            '.git/$name': '${file.readAsBytesSync()}',
      };
    }

    Future<bool> stashIsNoted() async =>
        File(p.join(await gitDir(), WaitingPoint.stashFile)).existsSync();

    Future<void> run(List<String> args) =>
        Process.run('git', args, workingDirectory: dir);

    Future<void> solve(String path) async {
      write(dir, path, 'both\n');
      await git(dir, ['add', path]);
    }

    /// `feature` and the current branch differ in two files.
    Future<void> twoConflicts() async {
      await git(dir, ['switch', '-q', 'feature']);
      await commit('d.txt', 'theirs\n');
      await git(dir, ['switch', '-q', 'main']);
      await commit('b.txt', 'ours\n');
      await commit('d.txt', 'ours\n');
    }

    /// Applies a stash that does not fit in a.txt, and returns the point.
    Future<String> applyStash() async {
      write(dir, 'a.txt', 'mine\n');
      await git(dir, ['stash', 'push', '-q', '-m', 'mine']);
      await commit('a.txt', 'two\n');
      final record = ActionRecord();
      final stash = await stashAt(dir);
      final result = await record.record(() => app.stashApply(repo, stash));
      expect(result.outcome, isNot(ActionOutcome.success));
      expect(await stashIsNoted(), isTrue);
      return record.point!;
    }

    Future<bool> isComplete(String action) async =>
        (await points.list(repo) as GitSuccess<List<RestorePoint>>).value
            .singleWhere((point) => point.action == action)
            .complete;

    Future<void> isRefused(String point) async {
      final before = await everything();
      final undone = await app.restorePoint(repo, point);
      expect(undone.outcome, ActionOutcome.failed);
      expect(undone.message, contains('changed after the action'));
      expect(await everything(), before);
      expect(await stashIsNoted(), isFalse);
    }

    for (final (how, inApp, branch, linked) in [
      ('in the app', true, false, false),
      ('in a terminal', false, false, false),
      ('in a terminal on another branch', false, true, false),
      ('in the app in a linked worktree', true, false, true),
    ]) {
      test('a stash is not undone over a merge started $how', () async {
        await twoConflicts();
        if (linked) {
          final folder = p.join(root.path, 'linked');
          await git(dir, ['worktree', 'add', '-q', '-b', 'side', folder]);
          dir = folder;
          repo = RepoLocation(const RepoId('linked'), dir, 'linked');
        }
        final point = await applyStash();
        await solve('a.txt');
        await git(dir, ['commit', '-qm', 'Solved']);
        if (branch) await git(dir, ['switch', '-qc', 'other']);
        if (inApp) {
          await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
          expect(await points.waiting(repo), isNotNull);
        } else {
          await run(['merge', 'feature']);
        }
        await solve('b.txt');
        write(dir, 'd.txt', 'half\n');
        expect(
          await git(dir, ['diff', '--name-only', '--diff-filter=U']),
          'd.txt\n',
        );
        await isRefused(point);
      });
    }

    for (final solved in [false, true]) {
      test('a stash is not undone over a merge that was quit on the same '
          'commit, ${solved ? 'solved' : 'half solved'}', () async {
        await twoConflicts();
        final point = await applyStash();
        await git(dir, ['reset', '-q', '--hard']);
        await run(['merge', 'feature']);
        await git(dir, ['merge', '--quit']);
        await solve('b.txt');
        if (solved) {
          await solve('d.txt');
          await points.settle(repo);
        }
        await isRefused(point);
      });
    }

    test(
      'a stash solved with one side, or without a file, is undone',
      () async {
        await commit('c.txt', 'c\n');
        write(dir, 'a.txt', 'mine\n');
        File(p.join(dir, 'c.txt')).deleteSync();
        await git(dir, ['stash', 'push', '-q', '-m', 'mine']);
        await commit('a.txt', 'two\n');
        await commit('c.txt', 'two\n');
        final before = await state();
        final record = ActionRecord();
        final stash = await stashAt(dir);
        await record.record(() => app.stashApply(repo, stash));
        await app.takeConflictSide(repo, 'a.txt', ours: true);
        await app.takeConflictSide(repo, 'c.txt', ours: false);
        expect(exists(dir, 'c.txt'), isFalse);
        await points.settle(repo);
        expect(await stashIsNoted(), isFalse);
        expect((await app.restorePoint(repo, record.point!)).message, isNull);
        expect(await state(), before);
      },
    );

    test('the point of a merge is not completed by a later stash', () async {
      await commit('b.txt', 'ours\n');
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      await git(dir, ['merge', '--abort']);
      write(dir, 'a.txt', 'mine\n');
      await git(dir, ['stash', 'push', '-q', '-m', 'mine']);
      await commit('a.txt', 'two\n');
      await run(['stash', 'apply']);
      await solve('a.txt');
      await points.settle(repo);
      expect(await isComplete('Merge feature'), isFalse);
      expect(exists(dir, '.git/${WaitingPoint.file}'), isFalse);
    });

    test('nor by the files of a merge that was quit', () async {
      await commit('b.txt', 'ours\n');
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      await git(dir, ['merge', '--quit']);
      await solve('b.txt');
      await points.settle(repo);
      expect(await isComplete('Merge feature'), isFalse);
      expect(exists(dir, '.git/${WaitingPoint.file}'), isFalse);
    });

    test('a commit is undone after the note of a merge went', () async {
      await commit('b.txt', 'ours\n');
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      await git(dir, ['merge', '--abort']);
      write(dir, 'a.txt', 'two\n');
      await git(dir, ['add', 'a.txt']);
      final record = ActionRecord();
      await record.record(
        () => GitCliWriteOperations(
          points: points,
        ).commit(repo, const CommitRequest(message: 'Second')),
      );
      await run(['merge', 'feature']);
      expect(await points.waiting(repo), isNull);
      await git(dir, ['merge', '--abort']);
      expect((await app.restorePoint(repo, record.point!)).message, isNull);
      expect(await git(dir, ['log', '-1', '--format=%s']), 'Change b.txt\n');
    });

    test('the note is nothing an undo asks about', () async {
      await commit('b.txt', 'ours\n');
      await run(['merge', 'feature']);
      write(dir, 'a.txt', 'mine\n');
      final record = ActionRecord();
      await record.record(
        () => points.protect(
          repo,
          'Discard a.txt',
          const RestoreWriteSet.files(['a.txt']),
          () async {
            await git(dir, ['checkout', '-q', '--', 'a.txt']);
            return const GitSuccess(null);
          },
        ),
      );
      await git(dir, ['merge', '--abort']);
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      expect(await points.waiting(repo), isNotNull);
      expect((await app.restorePoint(repo, record.point!)).message, isNull);
      expect(read(dir, 'a.txt'), 'mine\n');
      expect(await points.waiting(repo), isNotNull);
    });

    test('a commit that ends a merge is undone to the merge', () async {
      await commit('b.txt', 'ours\n');
      final before = await state();
      await app.merge(repo, 'feature', MergeStrategy.defaultStrategy);
      await solve('b.txt');
      final record = ActionRecord();
      await record.record(
        () => GitCliWriteOperations(
          points: points,
        ).commit(repo, const CommitRequest(message: 'Join')),
      );
      expect(exists(dir, '.git/${WaitingPoint.file}'), isFalse);
      expect((await app.restorePoint(repo, record.point!)).message, isNull);
      expect((await points.waiting(repo))!.action, 'Merge feature');
      final end = ActionRecord();
      await end.record(
        () => app.operationStep(
          repo,
          const StoppedOperation(op: InProgressOp.merge),
          OperationStep.resume,
        ),
      );
      expect((await app.restorePoint(repo, end.point!)).message, isNull);
      expect(await state(), before);
    });

    for (final (what, args) in [
      ('a rebase', ['rebase', 'main', 'feature']),
      ('a list of commits', ['cherry-pick', 'feature', 'more']),
    ]) {
      test('$what at the same commit is not the cherry-pick', () async {
        await git(dir, ['switch', '-qc', 'more', 'feature']);
        await commit('c.txt', 'more\n');
        await git(dir, ['switch', '-q', 'main']);
        await commit('b.txt', 'ours\n');
        await app.cherryPick(repo, CommitSha(await sha(dir, 'feature')));
        expect(await points.waiting(repo), isNotNull);
        await git(dir, ['cherry-pick', '--abort']);
        await run(args);
        expect(await git(dir, ['ls-files', '-u']), isNotEmpty);
        expect(await points.waiting(repo), isNull);
      });
    }
  });

  test('records the commands of the action, not those of its point', () async {
    final record = ActionRecord();
    await record.record(() => app.createBranch(repo, 'next'));
    expect(
      [for (final command in record.commands) command.arguments],
      everyElement(contains('next')),
    );
    expect(record.commands, isNotEmpty);
    expect(record.commands.map((command) => command.exitCode), everyElement(0));
  });

  group('permissions of an untracked file', () {
    final skip = Platform.isWindows ? 'Windows has no such permissions' : null;

    test('come back, and nobody else could read it meanwhile', () async {
      write(dir, 'secret.txt', 'mine\n');
      final path = p.join(dir, 'secret.txt');
      await Process.run('chmod', ['600', path]);
      final capture = await points.capture(
        repo,
        'Discard',
        const RestoreWriteSet.files(['secret.txt']),
      );
      final id = (capture as GitSuccess<RestoreCapture>).value.id!;
      File(path).deleteSync();
      await points.complete(repo, id);
      expect((await app.restorePoint(repo, id)).message, isNull);
      expect(FileStat.statSync(path).mode & 0x1FF, 0x180);
      expect(File(path).readAsStringSync(), 'mine\n');
    }, skip: skip);
  });
}
