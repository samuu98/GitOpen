import 'dart:typed_data';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_bisect.dart';
import 'package:gitopen/infrastructure/git/git_cli_partial_stash_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_sequencer_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_sync_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_worktree_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';

/// Thin facade over the per-concern CLI writers.
///
/// Owns nothing but the wiring: one [GitProcessRunner] (wrapped in a shared
/// [GitResultRunner] for failure classification) behind a
/// [GitCliWorktreeWriter] (stage/discard/commit), [GitCliRefWriter]
/// (branch/remote/tag/stash CRUD), [GitCliSequencerWriter]
/// (merge/rebase/cherry-pick/revert) and [GitCliSyncWriter]
/// (fetch/pull/push/clone).  Every interface method is a one-line delegation,
/// so behaviour lives in exactly one collaborator.
final class GitCliWriteOperations implements GitWriteOperations {
  GitCliWriteOperations({GitProcessRunner? runner, RestorePoints? points})
    : _points = points {
    final r = _runner = runner ?? GitProcessRunner();
    final git = GitResultRunner(r);
    _worktree = GitCliWorktreeWriter(git);
    _refs = GitCliRefWriter(git);
    _partialStash = GitCliPartialStashWriter(git);
    _sequencer = GitCliSequencerWriter(git);
    _sync = GitCliSyncWriter(r);
    _bisect = GitCliBisect(r);
  }

  /// Takes the restore points of the commits, which many places make.
  final RestorePoints? _points;
  late final GitProcessRunner _runner;
  late final GitCliWorktreeWriter _worktree;
  late final GitCliRefWriter _refs;
  late final GitCliPartialStashWriter _partialStash;
  late final GitCliSequencerWriter _sequencer;
  late final GitCliSyncWriter _sync;
  late final GitCliBisect _bisect;

  @override
  Future<GitResult<void>> bisectStart(
    RepoLocation r,
    String bad,
    String good,
  ) => _bisect.start(r, bad, good);

  @override
  Future<GitResult<void>> bisectGood(RepoLocation r) => _bisect.good(r);

  @override
  Future<GitResult<void>> bisectBad(RepoLocation r) => _bisect.bad(r);

  @override
  Future<GitResult<void>> bisectSkip(RepoLocation r) => _bisect.skip(r);

  @override
  Future<GitResult<void>> bisectReset(RepoLocation r) => _bisect.reset(r);

  // ---- Working tree / index ----------------------------------------------

  @override
  Future<GitResult<void>> initRepo(String directory) =>
      _worktree.initRepo(directory);

  @override
  Future<GitResult<void>> addWorktree(
    RepoLocation r,
    String path, {
    String? newBranch,
    String? ref,
  }) => _worktree.addWorktree(r, path, newBranch: newBranch, ref: ref);

  @override
  Future<GitResult<void>> removeWorktree(
    RepoLocation r,
    String path, {
    bool force = false,
  }) => _worktree.removeWorktree(r, path, force: force);

  @override
  Future<GitResult<bool>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    Uint8List content, {
    required Uint8List? expected,
  }) => _worktree.writeWorkingFile(
    r,
    relativePath,
    content,
    expected: expected,
  );

  @override
  Future<GitResult<void>> writeFileVersion(
    RepoLocation r,
    String path, {
    required String blob,
    required bool executable,
  }) => _worktree.writeFileVersion(r, path, blob: blob, executable: executable);

  @override
  Future<GitResult<void>> stageFiles(RepoLocation r, List<String> paths) =>
      _worktree.stageFiles(r, paths);

  @override
  Future<GitResult<void>> unstageFiles(RepoLocation r, List<String> paths) =>
      _worktree.unstageFiles(r, paths);

  @override
  Future<GitResult<void>> stagePatch(RepoLocation r, String unifiedDiff) =>
      _worktree.stagePatch(r, unifiedDiff);

  @override
  Future<GitResult<void>> unstagePatch(RepoLocation r, String unifiedDiff) =>
      _worktree.unstagePatch(r, unifiedDiff);

  @override
  Future<GitResult<void>> discardChanges(RepoLocation r, List<String> paths) =>
      _worktree.discardChanges(r, paths);

  @override
  Future<GitResult<void>> cleanUntracked(RepoLocation r, List<String> paths) =>
      _worktree.cleanUntracked(r, paths);

  @override
  Future<GitResult<List<String>>> undiscardablePaths(RepoLocation r) =>
      _worktree.undiscardablePaths(r);

  @override
  Future<GitResult<DiscardSelection>> selectDiscard(RepoLocation r) =>
      _worktree.selectDiscard(r);

  @override
  Future<GitResult<void>> discardSelected(
    RepoLocation r,
    DiscardSelection selection, {
    required void Function() onStart,
  }) => _worktree.discardSelected(r, selection, onStart: onStart);

  @override
  Future<GitResult<void>> takeConflictSide(
    RepoLocation r,
    String path, {
    required bool ours,
  }) => _worktree.takeConflictSide(r, path, ours: ours);

  @override
  Future<GitResult<void>> keepConflictedFile(RepoLocation r, String path) =>
      _worktree.keepConflictedFile(r, path);

  @override
  Future<GitResult<void>> discardPatch(
    RepoLocation r,
    String unifiedDiff,
  ) => _worktree.discardPatch(r, unifiedDiff);

  @override
  Future<GitResult<CommitSha>> commit(RepoLocation r, CommitRequest req) {
    Future<GitResult<CommitSha>> commit() => _worktree.commit(r, req);
    final points = _points;
    if (points == null) return commit();
    final subject = req.message.split('\n').first;
    final verb = req.amend ? 'Amend' : 'Commit';
    return points.offerUndo(
      r,
      subject.isEmpty ? '$verb without a message' : '$verb "$subject"',
      const RestoreWriteSet(head: true),
      commit,
    );
  }

  // ---- Ref / stash CRUD ---------------------------------------------------

  @override
  Future<GitResult<void>> createBranch(
    RepoLocation r,
    String name, {
    CommitSha? at,
    bool checkout = false,
  }) => _refs.createBranch(r, name, at: at, checkout: checkout);

  @override
  Future<GitResult<void>> checkout(
    RepoLocation r,
    String ref, {
    bool force = false,
    bool detach = false,
  }) => _refs.checkout(r, ref, force: force, detach: detach);

  @override
  Future<GitResult<void>> checkoutTrack(RepoLocation r, String remoteRef) =>
      _refs.checkoutTrack(r, remoteRef);

  @override
  Future<GitResult<void>> deleteBranchAt(
    RepoLocation r,
    String name,
    String sha, {
    String? worktree,
  }) => _refs.deleteBranchAt(r, name, sha, worktree: worktree);

  @override
  Future<GitResult<void>> renameBranch(
    RepoLocation r,
    String oldName,
    String newName,
  ) => _refs.renameBranch(r, oldName, newName);

  @override
  Future<GitResult<void>> setUpstream(
    RepoLocation r,
    String branch,
    String upstream,
  ) => _refs.setUpstream(r, branch, upstream);

  @override
  Future<GitResult<void>> addRemote(RepoLocation r, String name, String url) =>
      _refs.addRemote(r, name, url);

  @override
  Future<GitResult<void>> removeRemote(RepoLocation r, String name) =>
      _refs.removeRemote(r, name);

  @override
  Future<GitResult<void>> renameRemote(
    RepoLocation r,
    String oldName,
    String newName,
  ) => _refs.renameRemote(r, oldName, newName);

  @override
  Future<GitResult<void>> setRemoteUrl(
    RepoLocation r,
    String name,
    String url,
  ) => _refs.setRemoteUrl(r, name, url);

  @override
  Future<GitResult<void>> createTag(
    RepoLocation r,
    String name, {
    CommitSha? at,
    String? message,
  }) => _refs.createTag(r, name, at: at, message: message);

  @override
  Future<GitResult<void>> deleteTag(RepoLocation r, String name) =>
      _refs.deleteTag(r, name);

  @override
  Future<GitResult<void>> stashSave(
    RepoLocation r,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) => _refs.stashSave(
    r,
    message,
    includeUntracked: includeUntracked,
    stagedOnly: stagedOnly,
    paths: paths,
  );

  @override
  Future<GitResult<void>> stashPatch(
    RepoLocation r,
    List<String> patches,
    String message, {
    List<String>? worktreePatches,
  }) => _partialStash.stashPatch(
    r,
    patches,
    message,
    worktreePatches: worktreePatches,
  );

  @override
  Future<GitResult<void>> stashPop(RepoLocation r, Stash stash) =>
      _refs.stashPop(r, stash);

  @override
  Future<GitResult<void>> stashApply(RepoLocation r, Stash stash) =>
      _refs.stashApply(r, stash);

  @override
  Future<GitResult<void>> stashDrop(RepoLocation r, Stash stash) =>
      _refs.stashDrop(r, stash);

  @override
  Future<GitResult<void>> checkHistory(RepoLocation r, HistoryState expected) =>
      _refs.checkHistory(r, expected);

  @override
  Future<GitResult<void>> reset(
    RepoLocation r,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  ) => _refs.reset(r, to, mode, expected);

  @override
  Future<GitResult<SubmoduleStart>> readSubmodule(
    RepoLocation r,
    String path,
  ) => _sync.readSubmodule(r, path);

  @override
  Future<GitResult<void>> keepSubmoduleWork(
    RepoLocation r,
    String path,
    SubmoduleWork work,
  ) => _sync.keepSubmoduleWork(r, path, work);

  @override
  Stream<GitProgress> updateSubmodule(
    RepoLocation r,
    String path, {
    required bool init,
    AuthSpec? auth,
  }) => _sync.updateSubmodule(r, path, init: init, auth: auth);

  // ---- Sequencing (merge/rebase/cherry-pick/revert) -----------------------

  @override
  Future<GitResult<MergeOutcome>> merge(
    RepoLocation r,
    String ref, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
  }) => _sequencer.merge(r, ref, strategy: strategy);

  @override
  Future<GitResult<void>> mergeAbort(RepoLocation r) =>
      _sequencer.mergeAbort(r);

  @override
  Future<GitResult<CommitSha>> mergeContinue(
    RepoLocation r, {
    AuthSpec? auth,
  }) => _sequencer.mergeContinue(r, auth);

  @override
  Future<GitResult<MergePreview>> previewMerge(RepoLocation r, String ref) =>
      _sequencer.previewMerge(r, ref);

  @override
  Future<GitResult<List<String>>> rebasePaths(
    RepoLocation r,
    String onto,
    HistoryState expected, {
    required bool scripted,
  }) => _sequencer.rebasePaths(r, onto, expected, scripted: scripted);

  @override
  Future<GitResult<RebaseOutcome>> rebase(
    RepoLocation r,
    String upstream,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) => _sequencer.rebase(r, upstream, expected, point, onEnded);

  @override
  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    RebaseStart start,
    List<RebaseTodoEntry> plan, {
    String? point,
    OnRebaseEnded? onEnded,
  }) => _sequencer.interactiveRebase(r, start, plan, point, onEnded);

  @override
  Future<GitResult<void>> rebaseAbort(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
  }) => _sequencer.rebaseAbort(r, onEnded);

  @override
  Future<GitResult<List<String>?>> rebaseContinue(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  }) => _sequencer.rebaseContinue(r, onEnded, auth);

  @override
  Future<GitResult<List<String>?>> rebaseSkip(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  }) => _sequencer.rebaseSkip(r, onEnded, auth);

  @override
  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) => _sequencer.rewordCommit(r, sha, message, expected, point, onEnded);

  @override
  Future<GitResult<RebaseOutcome>> editAtCommit(
    RepoLocation r,
    CommitSha sha,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) => _sequencer.editAtCommit(r, sha, expected, point, onEnded);

  @override
  Future<GitResult<Addition>> readAddition(RepoLocation r, CommitSha target) =>
      _sequencer.readAdditionTo(r, target);

  @override
  Future<GitResult<RebaseOutcome>> addToCommit(
    RepoLocation r,
    Addition addition, {
    bool sign = false,
    String? point,
    OnRebaseEnded? onEnded,
  }) => _sequencer.addToCommit(r, addition, point, onEnded, sign: sign);

  @override
  Future<GitResult<CherryPickOutcome>> cherryPick(
    RepoLocation r,
    CommitSha sha,
  ) => _sequencer.cherryPick(r, sha);

  @override
  Future<GitResult<void>> cherryPickAbort(RepoLocation r) =>
      _sequencer.cherryPickAbort(r);

  @override
  Future<GitResult<List<String>?>> cherryPickContinue(RepoLocation r) =>
      _sequencer.cherryPickContinue(r);

  @override
  Future<GitResult<List<String>?>> cherryPickSkip(RepoLocation r) =>
      _sequencer.cherryPickSkip(r);

  @override
  Future<GitResult<RevertOutcome>> revert(RepoLocation r, CommitSha sha) =>
      _sequencer.revert(r, sha);

  @override
  Future<GitResult<void>> revertAbort(RepoLocation r) =>
      _sequencer.revertAbort(r);

  @override
  Future<GitResult<List<String>?>> revertContinue(RepoLocation r) =>
      _sequencer.revertContinue(r);

  @override
  Future<GitResult<List<String>?>> revertSkip(RepoLocation r) =>
      _sequencer.revertSkip(r);

  @override
  Future<GitResult<List<String>?>> commitEmpty(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  }) => _sequencer.commitEmpty(r, onEnded, auth);

  // ---- Remote sync (streaming) --------------------------------------------

  @override
  Stream<GitProgress> fetch(
    RepoLocation r, {
    String? remote,
    bool all = false,
    AuthSpec? auth,
  }) => _sync.fetch(r, remote: remote, all: all, auth: auth);

  @override
  Stream<GitProgress> fetchRefspec(
    RepoLocation r,
    String remote,
    String refspec, {
    AuthSpec? auth,
  }) => _sync.fetchRefspec(r, remote, refspec, auth: auth);

  @override
  Future<GitResult<PullRequestCheckout>> resolvePullRequest(
    RepoLocation r,
    String fetched,
    int number,
  ) => _refs.resolvePullRequest(r, fetched, number);

  @override
  Future<GitResult<void>> checkoutPullRequest(
    RepoLocation r,
    PullRequestCheckout request,
  ) => _refs.checkoutPullRequest(r, request);

  @override
  Future<GitResult<PullStart>> preparePull(
    RepoLocation r, {
    PullSource? from,
  }) => _sync.preparePull(r, from: from);

  @override
  Stream<GitProgress> fetchForPull(
    RepoLocation r,
    PullStart start, {
    AuthSpec? auth,
  }) => _sync.fetchForPull(r, start, auth: auth);

  @override
  Future<GitResult<String?>> fetchedByPull(
    RepoLocation r,
    PullStart start,
    PullStrategy strategy,
  ) => _sync.fetchedByPull(r, start, strategy);

  @override
  Future<GitResult<int?>> rewrittenIncoming(RepoLocation r, PullStart start) =>
      _sync.rewrittenIncoming(r, start);

  @override
  Future<GitResult<PullStopped?>> integratePull(
    RepoLocation r,
    PullStart start,
    String sha,
    PullStrategy strategy, {
    AuthSpec? auth,
    bool stash = false,
  }) => _sync.integratePull(r, start, sha, strategy, auth: auth, stash: stash);

  @override
  Future<({String id, String? remote})?> openIntegration(RepoLocation r) =>
      _sync.openIntegration(r);

  @override
  Future<GitResult<SubmoduleUpdate?>> submodulesToUpdate(
    RepoLocation r,
    PullStart start,
  ) => _sync.submodulesToUpdate(r, start);

  @override
  Stream<GitProgress> cloneSubmodules(
    RepoLocation r,
    String folder,
    List<String> paths,
    PullStrategy strategy, {
    AuthSpec? auth,
  }) => _sync.cloneSubmodules(folder, paths, strategy, auth: auth);

  @override
  Stream<GitProgress> updatePulledSubmodules(
    RepoLocation r,
    PullStrategy strategy, {
    AuthSpec? auth,
  }) => _sync.updatePulledSubmodules(r, strategy, auth: auth);

  @override
  Future<void> finishPull(RepoLocation r, PullStart start) =>
      _sync.finishPull(r, start);

  @override
  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool pushTags = false,
    AuthSpec? auth,
  }) => _sync.push(
    r,
    remote: remote,
    ref: ref,
    pushTags: pushTags,
    auth: auth,
  );

  @override
  Future<GitResult<String>> pushRemote(RepoLocation r) => _sync.pushRemote(r);

  @override
  Future<GitResult<ForcePushTarget>> resolveForcePush(
    RepoLocation r, {
    String? branch,
    String? to,
  }) => _sync.resolveForcePush(r, branch: branch, to: to);

  @override
  Future<GitResult<UnknownCommits?>> checkForcePush(
    RepoLocation r,
    ForcePushTarget target,
  ) => _sync.checkForcePush(r, target);

  @override
  Stream<GitProgress> forcePush(
    RepoLocation r,
    ForcePushTarget target, {
    AuthSpec? auth,
  }) => _sync.forcePush(r, target, auth: auth);

  @override
  String? leftLock(String message) => _runner.leftLock(message);

  @override
  Future<GitResult<void>> removeLeftLock(String path) =>
      _worktree.removeLeftLock(path);

  @override
  Stream<GitProgress> clone(String url, String destination, {AuthSpec? auth}) =>
      _sync.clone(url, destination, auth: auth);

  @override
  Stream<GitProgress> deleteRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  }) => _sync.deleteRemoteBranch(r, remoteRef, sha: sha, auth: auth);

  @override
  Stream<GitProgress> restoreRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  }) => _sync.restoreRemoteBranch(r, remoteRef, sha: sha, auth: auth);
}
