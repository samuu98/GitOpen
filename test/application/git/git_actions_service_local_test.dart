import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

import '../../_helpers/restore_points.dart';

/// Fake write op for the local (non-streaming) actions: returns canned
/// GitResults so the mapping to [ActionResult] can be asserted without git.
class _FakeWrite implements GitWriteOperations {
  GitResult<MergeOutcome> mergeResult = const GitSuccess<MergeOutcome>(
    MergeUpToDate(),
  );
  GitResult<CherryPickOutcome> cherryResult =
      const GitSuccess<CherryPickOutcome>(CherryPickConflict(['x.txt']));
  GitResult<void> resetResult = const GitSuccess<void>(null);
  GitResult<void> historyResult = const GitSuccess<void>(null);
  GitResult<List<String>> pathsResult = const GitSuccess(['a.txt']);
  RebaseEnd? ended;
  GitResult<void> voidResult = const GitSuccess<void>(null);
  GitResult<CommitSha> shaResult = GitSuccess<CommitSha>(CommitSha('abcdef1'));
  GitResult<RebaseOutcome> interactiveResult = const GitSuccess<RebaseOutcome>(
    RebaseUpToDate(),
  );
  List<String>? lastStashPaths;
  bool? lastStashIncludeUntracked;

  @override
  Future<GitResult<MergeOutcome>> merge(
    RepoLocation r,
    String ref, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
  }) async => mergeResult;

  @override
  Future<GitResult<CherryPickOutcome>> cherryPick(
    RepoLocation r,
    CommitSha sha,
  ) async => cherryResult;

  @override
  Future<GitResult<void>> reset(
    RepoLocation r,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  ) async => resetResult;

  @override
  Future<GitResult<void>> checkHistory(
    RepoLocation r,
    HistoryState expected,
  ) async => historyResult;

  @override
  Future<GitResult<List<String>>> rebasePaths(
    RepoLocation r,
    String onto,
    HistoryState expected, {
    required bool scripted,
  }) async => pathsResult;

  @override
  Future<GitResult<void>> checkout(
    RepoLocation r,
    String ref, {
    bool force = false,
    bool detach = false,
  }) async => voidResult;

  @override
  Future<GitResult<void>> checkoutTrack(
    RepoLocation r,
    String remoteRef,
  ) async => voidResult;

  @override
  Future<GitResult<void>> createBranch(
    RepoLocation r,
    String name, {
    CommitSha? at,
    bool checkout = false,
  }) async => voidResult;

  @override
  Future<GitResult<void>> stashSave(
    RepoLocation r,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) async {
    lastStashIncludeUntracked = includeUntracked;
    lastStashPaths = List.of(paths);
    return voidResult;
  }

  @override
  Future<GitResult<void>> stashApply(RepoLocation r, Stash stash) async =>
      voidResult;

  @override
  Future<GitResult<void>> stashPop(RepoLocation r, Stash stash) async =>
      voidResult;

  @override
  Future<GitResult<void>> takeConflictSide(
    RepoLocation r,
    String path, {
    required bool ours,
  }) async => voidResult;

  @override
  Future<GitResult<void>> discardPatch(
    RepoLocation r,
    String unifiedDiff,
  ) async => voidResult;

  @override
  Future<GitResult<void>> rebaseAbort(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
  }) async {
    if (ended case final end?) onEnded?.call(end);
    return voidResult;
  }

  @override
  Future<GitResult<CommitSha>> mergeContinue(
    RepoLocation r, {
    AuthSpec? auth,
  }) async => shaResult;

  @override
  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    RebaseStart start,
    List<RebaseTodoEntry> plan, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async {
    if (ended case final end?) onEnded?.call(end);
    return interactiveResult;
  }

  @override
  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async => interactiveResult;

  @override
  Future<GitResult<RebaseOutcome>> editAtCommit(
    RepoLocation r,
    CommitSha sha,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async => interactiveResult;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

void main() {
  final repo = RepoLocation(RepoId.newId(), 'unused', 'test');
  final sha = CommitSha('abcdef1');
  final history = HistoryState(worktree: 'unused', head: sha);
  final start = RebaseStart(history: history, onto: sha, commits: [sha]);
  const strategy = MergeStrategy.defaultStrategy;

  GitActionsService service(
    _FakeWrite write, [
    FakeRestorePoints? points,
  ]) => GitActionsService(
    write: write,
    restorePoints: points ?? FakeRestorePoints(),
    resolveProfile: (_) async => null,
    errorText: (e) => e.toString(),
  );

  test('merge success → success, no message', () async {
    final write = _FakeWrite()
      ..mergeResult = const GitSuccess<MergeOutcome>(MergeUpToDate());
    final r = await service(write).merge(repo, 'feature', strategy);
    expect(r.outcome, ActionOutcome.success);
    expect(r.message, isNull);
  });

  test('merge conflict → conflict outcome + count message', () async {
    final write = _FakeWrite()
      ..mergeResult = const GitSuccess<MergeOutcome>(
        MergeConflict(['a.txt', 'b.txt']),
      );
    final r = await service(write).merge(repo, 'feature', strategy);
    expect(r.outcome, ActionOutcome.conflict);
    expect(r.message, contains('2 files. Solve them'));
  });

  test('merge failure → failed + "Merge failed:" message', () async {
    final write = _FakeWrite()
      ..mergeResult = const GitFailure<MergeOutcome>(
        GitErrorKind.conflict,
        'boom',
        'boom',
      );
    final r = await service(write).merge(repo, 'feature', strategy);
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Merge failed'));
  });

  test('cherryPick conflict → conflict + labelled message', () async {
    final write = _FakeWrite()
      ..cherryResult = const GitSuccess<CherryPickOutcome>(
        CherryPickConflict(['c.txt']),
      );
    final r = await service(write).cherryPick(repo, sha);
    expect(r.outcome, ActionOutcome.conflict);
    expect(r.message, contains('Cherry-pick conflict'));
  });

  test('reset success → success', () async {
    final write = _FakeWrite()..resetResult = const GitSuccess<void>(null);
    final r = await service(write).reset(repo, sha, ResetMode.hard, history);
    expect(r.outcome, ActionOutcome.success);
  });

  test('reset failure → failed + "Reset failed:" message', () async {
    final write = _FakeWrite()
      ..resetResult = const GitFailure<void>(
        GitErrorKind.other,
        'nope',
        'nope',
      );
    final r = await service(write).reset(repo, sha, ResetMode.hard, history);
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Reset failed'));
  });

  test('checkout success → success, no message', () async {
    final write = _FakeWrite()..voidResult = const GitSuccess<void>(null);
    final r = await service(write).checkout(repo, 'feature');
    expect(r.outcome, ActionOutcome.success);
    expect(r.message, isNull);
  });

  test(
    'checkout failure → failed + "Checkout failed:" error message',
    () async {
      final write = _FakeWrite()
        ..voidResult = const GitFailure<void>(
          GitErrorKind.other,
          'local changes',
          'local changes',
        );
      final r = await service(write).checkout(repo, 'feature');
      expect(r.outcome, ActionOutcome.failed);
      expect(r.message, contains('Checkout failed'));
      expect(r.severity, MessageSeverity.error);
    },
  );

  test('checkoutTrack success → success', () async {
    final write = _FakeWrite()..voidResult = const GitSuccess<void>(null);
    final r = await service(write).checkoutTrack(repo, 'origin/feature');
    expect(r.outcome, ActionOutcome.success);
  });

  test('checkoutTrack failure → "Checkout failed:" error message', () async {
    final write = _FakeWrite()
      ..voidResult = const GitFailure<void>(GitErrorKind.other, 'boom', 'boom');
    final r = await service(write).checkoutTrack(repo, 'origin/x');
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Checkout failed'));
  });

  group('recoverPoint', () {
    Future<ActionResult> recover(GitResult<RecoveredData> answer) => service(
      _FakeWrite(),
      FakeRestorePoints()..onRecover = (() async => answer),
    ).recoverPoint(repo, 'point', 'D:/copy');

    test('says which folder, branches and stashes were made', () async {
      final r = await recover(
        const GitSuccess(
          RecoveredData(branches: ['a', 'b'], folder: 'D:/copy', stashes: 1),
        ),
      );
      expect(r.outcome, ActionOutcome.success);
      expect(
        r.message,
        'New folder: D:/copy\n'
        'New branches: a, b\n'
        'Added to the stash list: 1 stash',
      );
    });

    test('says when no folder or nothing at all was made', () async {
      final branch = await recover(
        const GitSuccess(RecoveredData(branches: ['a'])),
      );
      expect(branch.message, startsWith('New branch: a\n'));
      expect(branch.message, endsWith('no folder was made.'));

      final nothing = await recover(
        const GitSuccess(RecoveredData(branches: [])),
      );
      expect(nothing.outcome, ActionOutcome.success);
      expect(nothing.message, startsWith('Nothing was copied'));
    });

    test('failure → labelled error message', () async {
      final r = await recover(
        const GitFailure(GitErrorKind.other, 'folder exists'),
      );
      expect(r.outcome, ActionOutcome.failed);
      expect(r.message, 'Copy failed: folder exists');
      expect(r.severity, MessageSeverity.error);
    });
  });

  test('createBranch failure → labelled error message', () async {
    final write = _FakeWrite()
      ..voidResult = const GitFailure<void>(
        GitErrorKind.other,
        'exists',
        'exists',
      );
    final r = await service(write).createBranch(repo, 'feature');
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Create branch failed'));
  });

  test('a silent stash error still points to Changes', () async {
    final actions = service(
      _FakeWrite()
        ..voidResult = const GitFailure<void>(GitErrorKind.other, '  '),
    );
    final stash = Stash(
      index: 0,
      sha: CommitSha('abcd1234'),
      message: 'work',
      createdAt: DateTime.utc(2026),
    );
    for (final act in [actions.stashApply, actions.stashPop]) {
      final result = await act(repo, stash);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('Changes'));
    }
  });

  test('stashPop failure → labelled error message', () async {
    final write = _FakeWrite()
      ..voidResult = const GitFailure<void>(
        GitErrorKind.conflict,
        'clash',
        'clash',
      );
    final r = await service(write).stashPop(
      repo,
      Stash(
        index: 0,
        sha: CommitSha('abcd1234'),
        message: 'wip',
        createdAt: DateTime(2026),
      ),
    );
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Stash pop failed'));
  });

  test(
    'stashSave forwards selected paths and include-untracked flag',
    () async {
      final write = _FakeWrite()..voidResult = const GitSuccess<void>(null);

      final r = await service(write).stashSave(
        repo,
        'partial',
        includeUntracked: true,
        paths: const ['lib/a.dart'],
      );

      expect(r.outcome, ActionOutcome.success);
      expect(write.lastStashIncludeUntracked, isTrue);
      expect(write.lastStashPaths, ['lib/a.dart']);
    },
  );

  test('mergeContinue success → success', () async {
    final write = _FakeWrite()
      ..shaResult = GitSuccess<CommitSha>(CommitSha('abcdef1'));
    final r = await service(write).mergeContinue(repo);
    expect(r.outcome, ActionOutcome.success);
  });

  test('rebaseAbort failure → labelled error message', () async {
    final write = _FakeWrite()
      ..voidResult = const GitFailure<void>(
        GitErrorKind.other,
        'no rebase',
        'no rebase',
      );
    final r = await service(write).rebaseAbort(repo);
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Abort rebase failed'));
  });

  test(
    'interactiveRebase conflict → conflict outcome + count message',
    () async {
      final write = _FakeWrite()
        ..interactiveResult = const GitSuccess<RebaseOutcome>(
          RebaseConflict(['a.txt', 'b.txt']),
        );
      final r = await service(
        write,
      ).interactiveRebase(repo, start, const <RebaseTodoEntry>[]);
      expect(r.outcome, ActionOutcome.conflict);
      expect(r.message, contains('2 files. Solve them'));
    },
  );

  test(
    'interactiveRebase failure → failed + "Rebase failed:" message',
    () async {
      final write = _FakeWrite()
        ..interactiveResult = const GitFailure<RebaseOutcome>(
          GitErrorKind.other,
          'dirty tree',
          'dirty tree',
        );
      final r = await service(
        write,
      ).interactiveRebase(repo, start, const <RebaseTodoEntry>[]);
      expect(r.outcome, ActionOutcome.failed);
      expect(r.message, contains('Rebase failed'));
    },
  );

  test('a changed history stops before the restore point and gives the typed '
      'message back', () async {
    const changed = GitFailure<Never>(
      GitErrorKind.other,
      historyChangedMessage,
      '',
    );
    final write = _FakeWrite()
      ..historyResult = changed
      ..pathsResult = changed;
    final points = FakeRestorePoints();
    final reset = await service(
      write,
      points,
    ).reset(repo, sha, ResetMode.soft, history);
    final reword = await service(
      write,
      points,
    ).rewordCommit(repo, sha, 'msg', history);

    expect(reset.message, historyChangedMessage);
    expect(reword.message, historyChangedMessage);
    expect(reword.unapplied.single.text, 'msg');
    expect(points.actions, isEmpty);
  });

  test('the restore point is completed only when the rebase ends', () async {
    final write = _FakeWrite();
    final points = FakeRestorePoints();
    final sut = service(write, points);
    await sut.interactiveRebase(repo, start, const []);
    expect(points.actions, hasLength(1));
    expect(points.completed, 0);

    write.ended = RebaseEnd(
      point: 'point',
      unapplied: [UnappliedMessage(sha, 'left')],
    );
    final result = await sut.rebaseAbort(repo);
    expect(points.completed, 1);
    expect(result.unapplied.single.text, 'left');
  });

  test('rewordCommit failure → failed + "Reword failed:" message', () async {
    final write = _FakeWrite()
      ..interactiveResult = const GitFailure<RebaseOutcome>(
        GitErrorKind.unknownRef,
        'no parent',
        'no parent',
      );
    final r = await service(write).rewordCommit(repo, sha, 'msg', history);
    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Reword failed'));
  });

  test('editAtCommit stopped-for-edit → success + guidance message', () async {
    final write = _FakeWrite()
      ..interactiveResult = const GitSuccess<RebaseOutcome>(
        RebaseStoppedForEdit(),
      );
    final r = await service(write).editAtCommit(repo, sha, history);
    expect(r.outcome, ActionOutcome.success);
    expect(r.message, contains('Continue'));
    expect(r.severity, MessageSeverity.info);
  });

  test('editAtCommit conflict → conflict outcome + count message', () async {
    final write = _FakeWrite()
      ..interactiveResult = const GitSuccess<RebaseOutcome>(
        RebaseConflict(['a.txt']),
      );
    final r = await service(write).editAtCommit(repo, sha, history);
    expect(r.outcome, ActionOutcome.conflict);
    expect(r.message, contains('1 file. Solve it'));
  });

  test('takeConflictSide success → success', () async {
    final write = _FakeWrite()..voidResult = const GitSuccess<void>(null);

    final r = await service(write).takeConflictSide(
      repo,
      'clash.txt',
      ours: true,
    );

    expect(r.outcome, ActionOutcome.success);
  });

  test('takeConflictSide failure → labelled Resolve error', () async {
    final write = _FakeWrite()
      ..voidResult = const GitFailure<void>(
        GitErrorKind.other,
        'no side',
        'no side',
      );

    final r = await service(write).takeConflictSide(
      repo,
      'clash.txt',
      ours: false,
    );

    expect(r.outcome, ActionOutcome.failed);
    expect(r.message, contains('Resolve failed: no side'));
  });
}
