import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/bisect_state.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_dir_probe.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

export 'package:gitopen/application/git/stopped_operation.dart'
    show InProgressOp;

final bisectStateProvider = FutureProvider.family
    .autoDispose<BisectState?, RepoLocation>((ref, repo) {
      return ref.watch(gitReadOperationsProvider).getBisectState(repo);
    });

final repoStateProvider = FutureProvider.family
    .autoDispose<InProgressOp, RepoLocation>(
      (ref, repo) async => inProgressOpOf(ref.watch(gitDirProbeProvider), repo),
    );

/// The operation [repo] is stopped in, as [probe] finds it.
InProgressOp inProgressOpOf(GitDirProbe probe, RepoLocation repo) {
  // `git rebase` creates one of these dirs while paused on a conflict;
  // REBASE_HEAD alone is unreliable (set by interactive rebase only). They come
  // first: a paused rebase can have any of the other files as well.
  if (probe.dirExists(repo, 'rebase-merge') ||
      probe.dirExists(repo, 'rebase-apply')) {
    return InProgressOp.rebase;
  }
  if (probe.fileExists(repo, 'MERGE_HEAD')) return InProgressOp.merge;
  if (probe.fileExists(repo, 'CHERRY_PICK_HEAD')) {
    return InProgressOp.cherryPick;
  }
  if (probe.fileExists(repo, 'REVERT_HEAD')) {
    return InProgressOp.revert;
  }
  // Between two commits, only the list of the next ones is left.
  switch (probe.firstWord(repo, 'sequencer/todo')) {
    case 'pick':
      return InProgressOp.cherryPick;
    case 'revert':
      return InProgressOp.revert;
  }
  // The rebase of one of its branches ended outside of the app.
  if (probe.fileExists(repo, stackStateFile)) return InProgressOp.rebase;
  if (probe.fileExists(repo, 'BISECT_LOG') ||
      probe.fileExists(repo, 'BISECT_START')) {
    return InProgressOp.bisect;
  }
  return InProgressOp.none;
}

/// Details of the operation in progress, or null when there is none. Read again
/// with every status: staging changes what can be done next.
final stoppedOperationProvider = FutureProvider.family
    .autoDispose<StoppedOperation?, RepoLocation>((ref, repo) async {
      final op = await ref.watch(repoStateProvider(repo).future);
      if (op == InProgressOp.none || op == InProgressOp.bisect) return null;
      await ref.watch(repoStatusProvider(repo).future);
      return ref.watch(gitReadOperationsProvider).getStoppedOperation(repo, op);
    });

/// The restore point of the start of the operation that waits in a repository.
final waitingPointProvider = FutureProvider.family
    .autoDispose<RestorePoint?, RepoLocation>((ref, repo) async {
      final stopped = await ref.watch(stoppedOperationProvider(repo).future);
      return stopped == null
          ? null
          : ref.watch(restorePointsProvider).waiting(repo);
    });
