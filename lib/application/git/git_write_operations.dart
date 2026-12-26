import 'dart:typed_data';

import 'package:equatable/equatable.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

enum PullStrategy { ffOnly, merge, rebase }

enum ResetMode { soft, mixed, hard }

/// Matches the longest configured remote prefix of a remote-tracking name.
String? remoteNameForBranch(String branch, Iterable<String> remotes) {
  String? match;
  for (final remote in remotes) {
    if (branch.startsWith('$remote/') &&
        (match == null || remote.length > match.length)) {
      match = remote;
    }
  }
  return match;
}

/// A single action in an interactive-rebase todo list. `edit` is
/// intentionally omitted — pausing for amend stays on the dedicated
/// edit-at-commit flow.
enum RebaseTodoAction { pick, reword, squash, fixup, drop }

/// One line of a generated interactive-rebase instruction list: apply
/// [action] to the commit [sha]. Entries are supplied to
/// [GitWriteOperations.interactiveRebase] in the desired FINAL order,
/// OLDEST-FIRST (the same order git writes its instruction sheet).
///
/// [message] applies to `reword` (the new commit message) and `squash`
/// (the combined message of its fold group). `null` keeps what git
/// proposes.
final class RebaseTodoEntry {
  const RebaseTodoEntry(this.sha, this.action, {this.message});
  final CommitSha sha;
  final RebaseTodoAction action;
  final String? message;
}

/// Shown when a rewrite is refused because the history is not the one the
/// user was looking at.
const historyChangedMessage = 'History changed: open it again';

/// Where a worktree was when the user chose to rewrite its history.
final class HistoryState extends Equatable {
  const HistoryState({
    required this.worktree,
    required this.head,
    this.branch,
  });

  /// Root folder of the worktree.
  final String worktree;

  /// Full name of the branch HEAD is on, or null when it is detached.
  final String? branch;
  final CommitSha head;

  @override
  List<Object?> get props => [worktree, branch, head.value];
}

/// The commits an interactive rebase was planned on.
final class RebaseStart {
  const RebaseStart({
    required this.history,
    required this.onto,
    required this.commits,
  });

  final HistoryState history;
  final CommitSha onto;

  /// Every commit in `onto..HEAD`, OLDEST-FIRST.
  final List<CommitSha> commits;
}

/// A message the user typed for [commit] that no commit has.
final class UnappliedMessage {
  const UnappliedMessage(this.commit, this.text);
  final CommitSha commit;
  final String text;
}

/// The staged changes to add to the commit [target], and what is made again
/// for it.
final class Addition {
  const Addition({
    required this.target,
    required this.history,
    required this.onto,
    required this.commits,
    required this.paths,
    required this.staged,
  });

  final CommitSha target;
  final HistoryState history;

  /// The parent of [target], or null when it is the first commit.
  final CommitSha? onto;

  /// [target] and every commit after it, OLDEST-FIRST.
  final List<CommitSha> commits;

  /// What [commits] change.
  final List<String> paths;

  /// What is staged, as git names it.
  final String staged;
}

/// What a restore point still has to put back after a rebase that ran over
/// local changes.
enum PutBack {
  /// The bytes of the files git wrote again with the same content for it.
  bytes,

  /// Everything: what the rebase was for did not happen.
  all,
}

/// How a rebase that is no longer in progress ended.
final class RebaseEnd {
  const RebaseEnd({
    this.point,
    this.rewritten,
    this.unapplied = const [],
    this.putBack,
    this.stashed = false,
  });

  /// Restore point taken before the rebase started.
  final String? point;

  /// Original commits no longer on the branch after an interactive rebase.
  final int? rewritten;
  final List<UnappliedMessage> unapplied;

  /// Null when the rebase did not run over local changes.
  final PutBack? putBack;

  /// Whether the local changes did not fit on the result: git leaves them in
  /// the stash list.
  final bool stashed;
}

/// Called when a rebase step leaves no rebase in progress, even when it
/// failed or never started.
typedef OnRebaseEnded = void Function(RebaseEnd end);

/// What a discard before a checkout removes, as it was when it was listed.
final class DiscardSelection extends Equatable {
  const DiscardSelection({
    required this.head,
    required this.restored,
    required this.deleted,
  });

  /// The branch and commit it was read on.
  final String head;

  /// Files that go back to the last commit, with what each of them held.
  final Map<String, String> restored;

  /// Files the last commit does not have, with what each of them held.
  final Map<String, String> deleted;

  @override
  List<Object?> get props => [head, restored, deleted];
}

/// The local branch of a pull request and the commit fetched for it.
final class PullRequestCheckout {
  const PullRequestCheckout({
    required this.branch,
    required this.sha,
    required this.freeName,
    this.tip,
    this.isCurrent = false,
    this.ownCommits = false,
    this.worktree,
  });

  final String branch;
  final String sha;

  /// Commit [branch] is at, or null when it does not exist.
  final String? tip;
  final bool isCurrent;

  /// Whether [branch] has commits the pull request does not have.
  final bool ownCommits;

  /// Another worktree that has [branch] checked out.
  final String? worktree;

  /// A branch name nothing uses yet.
  final String freeName;

  /// The same commit on a new branch named [freeName].
  PullRequestCheckout onNewBranch() =>
      PullRequestCheckout(branch: freeName, sha: sha, freeName: freeName);
}

/// What a force push of the current branch replaces, and with what.
final class ForcePushTarget extends Equatable {
  const ForcePushTarget({
    required this.branch,
    required this.sha,
    required this.remote,
    required this.urls,
    required this.ref,
    required this.hasUpstream,
    this.tracking,
    this.expected,
    this.named = false,
    this.explicitRemote = false,
  });

  /// Short name and commit of the local branch.
  final String branch;
  final String sha;

  final String remote;
  final List<String> urls;

  /// Full name of the branch on the server.
  final String ref;
  final bool hasUpstream;

  /// Local ref that follows [ref], and the commit it is at. Null when the
  /// branch is not known to be on the server.
  final String? tracking;
  final String? expected;

  /// Asked for by its name, whether it is checked out or not.
  final bool named;

  /// Push branch uses the selected remote and a same-name ref.
  final bool explicitRemote;

  String get destination => ref.replaceFirst('refs/heads/', '');

  @override
  List<Object?> get props => [
    branch,
    sha,
    remote,
    urls,
    ref,
    hasUpstream,
    tracking,
    expected,
    named,
    explicitRemote,
  ];
}

/// Commits a force push removes from the server branch that are not in the
/// history of the local one.
final class UnknownCommits extends Equatable {
  const UnknownCommits(this.count, this.first);
  final int count;

  /// Short id and subject of the newest ones.
  final List<String> first;

  @override
  List<Object?> get props => [count, first];
}

/// A pull from the specific server branch that refused a push.
typedef PullSource = ({String branch, String remote, String ref});

/// Where a pull started, read before its fetch.
final class PullStart {
  const PullStart({
    required this.branch,
    required this.remote,
    required this.source,
    required this.fetched,
    this.head,
    this.forkPoint,
    this.previousTip,
    this.submoduleUrls = const [],
  });

  /// Short name of the current branch, and its commit unless it has none.
  final String branch;
  final String? head;

  final String remote;

  /// Full name of the branch to pull, on [remote].
  final String source;

  /// Private ref this pull, and no other command, fetches [source] into.
  final String fetched;

  /// Commit of the upstream the branch was started from, before the fetch.
  final String? forkPoint;

  /// Last known server tip, which need not be on the local branch.
  final String? previousTip;

  /// The servers of the submodules here, which the fetch contacts too: only
  /// when `submodule.recurse` is on.
  final List<String> submoduleUrls;

  String get label =>
      '$remote/${source.replaceFirst(RegExp('^refs/[^/]+/'), '')}';
}

/// The URLs of the submodules a pull updates, and the paths of those without a
/// repository by the worktree they are in.
typedef SubmoduleUpdate = ({
  List<String> urls,
  Map<String, List<String>> missing,
});

/// The commits a submodule is at that none of its branches or remotes has: how
/// many, the last one, and the name of the new branch that keeps them.
typedef SubmoduleWork = ({int count, String head, String branch});

/// What an update of one submodule starts from: the URLs it can contact,
/// whether git has to clone it, and the commits it would leave behind.
typedef SubmoduleStart = ({
  List<String> urls,
  bool missing,
  SubmoduleWork? work,
});

/// A pull whose merge or rebase waits for Continue.
final class PullStopped {
  const PullStopped(this.conflicts, {this.stashNotice});

  final String? stashNotice;

  /// Files still in conflict: none when git had recorded every resolution.
  final List<String> conflicts;
}

abstract interface class GitWriteOperations {
  Future<GitResult<void>> bisectStart(
    RepoLocation r,
    String bad,
    String good,
  );
  Future<GitResult<void>> bisectGood(RepoLocation r);
  Future<GitResult<void>> bisectBad(RepoLocation r);
  Future<GitResult<void>> bisectSkip(RepoLocation r);
  Future<GitResult<void>> bisectReset(RepoLocation r);

  /// Initialises a new repository at [directory] (`git init <dir>`), creating
  /// the directory (and parents) when missing.
  Future<GitResult<void>> initRepo(String directory);

  /// Adds a linked worktree at [path]. With [newBranch] set, creates that
  /// branch there (`-b`); otherwise checks out [ref] (a branch may only be
  /// checked out in one worktree at a time).
  Future<GitResult<void>> addWorktree(
    RepoLocation r,
    String path, {
    String? newBranch,
    String? ref,
  });

  /// Removes the linked worktree at [path] (`git worktree remove`); [force]
  /// discards local modifications in it.
  Future<GitResult<void>> removeWorktree(
    RepoLocation r,
    String path, {
    bool force = false,
  });

  /// Writes [content] to the working-tree file at [relativePath] (relative to
  /// `r.path`) while it still holds [expected], null meaning that there is no
  /// file. Returns false, and writes nothing, when it holds something else.
  Future<GitResult<bool>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    Uint8List content, {
    required Uint8List? expected,
  });

  /// Writes [blob] to the file at [path] as a checkout would: with the filters,
  /// line endings and permissions it has now. The index stays as it is, and
  /// nothing else on disk gives way to the file.
  Future<GitResult<void>> writeFileVersion(
    RepoLocation r,
    String path, {
    required String blob,
    required bool executable,
  });

  Future<GitResult<void>> stageFiles(RepoLocation r, List<String> paths);
  Future<GitResult<void>> unstageFiles(RepoLocation r, List<String> paths);

  /// Applies a single-file patch carrying the complete index preimage.
  Future<GitResult<void>> stagePatch(RepoLocation r, String unifiedDiff);

  /// Reverse-applies a single-file patch carrying the current index content.
  Future<GitResult<void>> unstagePatch(RepoLocation r, String unifiedDiff);
  Future<GitResult<void>> discardChanges(RepoLocation r, List<String> paths);

  /// Deletes untracked paths from the working tree. Untracked files cannot
  /// be restored via `checkout`, so the only way to "discard" them is to
  /// remove them. Mirrors `git clean -f -- <paths>` (no `-d`).
  Future<GitResult<void>> cleanUntracked(RepoLocation r, List<String> paths);

  /// Changes a discard cannot undo: submodules that changed, untracked nested
  /// repositories, and names that cannot be passed to git.
  Future<GitResult<List<String>>> undiscardablePaths(RepoLocation r);

  /// Every staged, unstaged and untracked change, file by file. Refuses when
  /// discarding them would lose something that is not in the list.
  Future<GitResult<DiscardSelection>> selectDiscard(RepoLocation r);

  /// Discards [selection], or refuses when anything changed since it was
  /// read. [onStart] is called right before the first change.
  Future<GitResult<void>> discardSelected(
    RepoLocation r,
    DiscardSelection selection, {
    required void Function() onStart,
  });

  /// Resolves a conflicted [path] to what one side has there: its version, or
  /// no file at all. A submodule changes in the index only. Refuses when the
  /// path is not in conflict any more.
  Future<GitResult<void>> takeConflictSide(
    RepoLocation r,
    String path, {
    required bool ours,
  });

  /// Resolves a conflicted [path] to the file as it is on disk, or to the
  /// version a side has when there is none.
  Future<GitResult<void>> keepConflictedFile(RepoLocation r, String path);

  /// Reverses [unifiedDiff], carrying its complete worktree preimage, in the
  /// working tree.
  Future<GitResult<void>> discardPatch(RepoLocation r, String unifiedDiff);

  Future<GitResult<CommitSha>> commit(RepoLocation r, CommitRequest req);

  Future<GitResult<void>> createBranch(
    RepoLocation r,
    String name, {
    CommitSha? at,
    bool checkout = false,
  });
  Future<GitResult<void>> checkout(
    RepoLocation r,
    String ref, {
    bool force = false,
    bool detach = false,
  });

  /// Creates and checks out a local branch tracking [remoteRef]
  /// (`git checkout --track <remoteRef>`). Git derives the local name by
  /// stripping the remote prefix; fails if that local branch already exists.
  Future<GitResult<void>> checkoutTrack(RepoLocation r, String remoteRef);

  /// Deletes the local branch [name] only while it is at [sha]. When it is
  /// checked out in [worktree], that one is left detached at [sha].
  Future<GitResult<void>> deleteBranchAt(
    RepoLocation r,
    String name,
    String sha, {
    String? worktree,
  });
  Future<GitResult<void>> renameBranch(
    RepoLocation r,
    String oldName,
    String newName,
  );
  Future<GitResult<void>> setUpstream(
    RepoLocation r,
    String branch,
    String upstream,
  );

  Future<GitResult<void>> addRemote(RepoLocation r, String name, String url);
  Future<GitResult<void>> removeRemote(RepoLocation r, String name);
  Future<GitResult<void>> renameRemote(
    RepoLocation r,
    String oldName,
    String newName,
  );
  Future<GitResult<void>> setRemoteUrl(RepoLocation r, String name, String url);

  Future<GitResult<void>> createTag(
    RepoLocation r,
    String name, {
    CommitSha? at,
    String? message,
  });
  Future<GitResult<void>> deleteTag(RepoLocation r, String name);

  Stream<GitProgress> fetch(
    RepoLocation r, {
    String? remote,
    bool all = false,
    AuthSpec? auth,
  });

  /// `git fetch <remote> <refspec>` - fetches one explicit refspec.
  Stream<GitProgress> fetchRefspec(
    RepoLocation r,
    String remote,
    String refspec, {
    AuthSpec? auth,
  });

  /// Compares the pull request fetched into [fetched] with its local branch
  /// `pr/<number>`.
  Future<GitResult<PullRequestCheckout>> resolvePullRequest(
    RepoLocation r,
    String fetched,
    int number,
  );

  /// Creates the branch of [request], or moves it forward from the commit it
  /// was at, and checks it out.
  Future<GitResult<void>> checkoutPullRequest(
    RepoLocation r,
    PullRequestCheckout request,
  );

  /// Reads what a pull of the current branch starts from.
  Future<GitResult<PullStart>> preparePull(RepoLocation r, {PullSource? from});
  Stream<GitProgress> fetchForPull(
    RepoLocation r,
    PullStart start, {
    AuthSpec? auth,
  });

  /// The commit the fetch of [start] brought, or null when the branch already
  /// has it. Refuses when the branch or its commit is not the one in [start].
  Future<GitResult<String?>> fetchedByPull(
    RepoLocation r,
    PullStart start,
    PullStrategy strategy,
  );

  /// Incoming commits, only when a previous server tip was dropped.
  Future<GitResult<int?>> rewrittenIncoming(RepoLocation r, PullStart start);

  /// Merges [sha] into the branch of [start], or rebases it, signed in with
  /// [auth]. Returns null when it is done.
  Future<GitResult<PullStopped?>> integratePull(
    RepoLocation r,
    PullStart start,
    String sha,
    PullStrategy strategy, {
    AuthSpec? auth,
    bool stash = false,
  });

  /// The merge or rebase that waits for the user, if any. The id is never the
  /// same for two of them; the remote is the one of the branch in a rebase.
  Future<({String id, String? remote})?> openIntegration(RepoLocation r);

  /// The submodules when `git pull` would move some after the pull of [start];
  /// null when there is nothing to move.
  Future<GitResult<SubmoduleUpdate?>> submodulesToUpdate(
    RepoLocation r,
    PullStart start,
  );

  /// Clones the submodules at [paths] in the worktree [folder], where they have
  /// no repository yet. Stopping it removes the clones that are not complete.
  Stream<GitProgress> cloneSubmodules(
    RepoLocation r,
    String folder,
    List<String> paths,
    PullStrategy strategy, {
    AuthSpec? auth,
  });

  /// Moves the submodules as `git pull` does once it has integrated. Stopping
  /// it can leave one half checked out, which git does not repair.
  Stream<GitProgress> updatePulledSubmodules(
    RepoLocation r,
    PullStrategy strategy, {
    AuthSpec? auth,
  });

  /// Removes the private ref of [start].
  Future<void> finishPull(RepoLocation r, PullStart start);

  /// Pushes [ref], a full branch or tag ref, to the same ref on [remote].
  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool pushTags = false,
    AuthSpec? auth,
  });

  /// The remote a push of the current branch goes to.
  Future<GitResult<String>> pushRemote(RepoLocation r);

  /// Where a force push of the current branch goes with the settings of now.
  Future<GitResult<ForcePushTarget>> resolveForcePush(
    RepoLocation r, {
    String? branch,
    String? to,
  });

  /// Refuses when [target] is not what [resolveForcePush] gives any more.
  /// Returns the commits of the server branch the local one does not know.
  Future<GitResult<UnknownCommits?>> checkForcePush(
    RepoLocation r,
    ForcePushTarget target,
  );

  /// Replaces the server branch while it is at the commit in [target].
  Stream<GitProgress> forcePush(
    RepoLocation r,
    ForcePushTarget target, {
    AuthSpec? auth,
  });

  /// The index lock [message] complains about, when a command the app stopped
  /// left it.
  String? leftLock(String message);

  /// Removes the lock [leftLock] found, if it is still that one.
  Future<GitResult<void>> removeLeftLock(String path);

  /// `git push <remote> --delete <branch>` — deletes [remoteRef]
  /// (`<remote>/<branch>`) on the server while it is at [sha], with progress +
  /// auth.
  Stream<GitProgress> deleteRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  });

  /// Creates [remoteRef] on the server again at [sha], unless it is there.
  Stream<GitProgress> restoreRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  });

  Future<GitResult<void>> stashSave(
    RepoLocation r,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  });
  Future<GitResult<void>> stashPatch(
    RepoLocation r,
    List<String> patches,
    String message, {
    List<String>? worktreePatches,
  });

  /// Applies [stash], then drops it; it stays when it does not apply cleanly.
  Future<GitResult<void>> stashPop(RepoLocation r, Stash stash);
  Future<GitResult<void>> stashApply(RepoLocation r, Stash stash);

  /// Drops exactly [stash], or refuses when it is not in the list any more.
  Future<GitResult<void>> stashDrop(RepoLocation r, Stash stash);

  Future<GitResult<MergeOutcome>> merge(
    RepoLocation r,
    String ref, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
  });
  Future<GitResult<void>> mergeAbort(RepoLocation r);
  Future<GitResult<CommitSha>> mergeContinue(RepoLocation r, {AuthSpec? auth});

  /// Dry-run check: does merging [ref] into HEAD produce conflicts?
  /// Implemented with `git merge-tree` so the working tree is not touched.
  Future<GitResult<MergePreview>> previewMerge(RepoLocation r, String ref);

  Future<GitResult<CherryPickOutcome>> cherryPick(
    RepoLocation r,
    CommitSha sha,
  );
  Future<GitResult<void>> cherryPickAbort(RepoLocation r);

  /// The steps that go on with an operation return null when that ended or
  /// paused as planned, or the files in conflict, possibly none, when it
  /// stopped at another commit. A step that leaves it where it was fails.
  Future<GitResult<List<String>?>> cherryPickContinue(RepoLocation r);
  Future<GitResult<List<String>?>> cherryPickSkip(RepoLocation r);

  Future<GitResult<RevertOutcome>> revert(RepoLocation r, CommitSha sha);
  Future<GitResult<void>> revertAbort(RepoLocation r);
  Future<GitResult<List<String>?>> revertContinue(RepoLocation r);
  Future<GitResult<List<String>?>> revertSkip(RepoLocation r);

  /// Commits the rebased, picked or reverted commit git stopped at although it
  /// changes nothing, with the message typed for it or its own, then goes on
  /// with what is left.
  Future<GitResult<List<String>?>> commitEmpty(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  });

  /// Refuses when the worktree is not where [expected] says any more.
  Future<GitResult<void>> checkHistory(RepoLocation r, HistoryState expected);

  Future<GitResult<void>> reset(
    RepoLocation r,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  );

  /// Paths changed by the commits a rebase of [expected] onto [onto] replays.
  /// Fails when the rebase would write over ignored files. One that is
  /// [scripted] looks for those by itself.
  Future<GitResult<List<String>>> rebasePaths(
    RepoLocation r,
    String onto,
    HistoryState expected, {
    required bool scripted,
  });

  /// Every rebase keeps [point], the restore point taken for it, until it
  /// ends, and gives it back to [onEnded].
  Future<GitResult<RebaseOutcome>> rebase(
    RepoLocation r,
    String upstream,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  });

  /// Runs a non-interactive *interactive* rebase: replays [plan] onto the base
  /// of [start] using a scripted todo list, with no editor prompts. [plan]
  /// lists every commit of [start] once, in the desired FINAL order,
  /// OLDEST-FIRST (git todo order); `squash`/`fixup` fold a commit into the
  /// entry above it, `drop` removes it. Refuses when the commits are not those
  /// of [start] any more, or when one is a merge.
  /// Returns the same [RebaseOutcome] variants as [rebase].
  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    RebaseStart start,
    List<RebaseTodoEntry> plan, {
    String? point,
    OnRebaseEnded? onEnded,
  });

  Future<GitResult<void>> rebaseAbort(RepoLocation r, {OnRebaseEnded? onEnded});
  Future<GitResult<List<String>?>> rebaseContinue(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  });

  /// Refuses to skip a commit that later ones fold into: git would fold them
  /// into the commit before it.
  Future<GitResult<List<String>?>> rebaseSkip(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  });

  /// Rewrites the message of [sha] (which must be reachable from HEAD without
  /// merges, and not the root commit) via a scripted `rebase -i`, replaying
  /// the commits after it. Conflict-bearing like [rebase].
  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  });

  /// Starts a scripted `rebase -i` that pauses at [sha] (todo `edit`) so the
  /// user can amend it; returns [RebaseStoppedForEdit] once paused. Finish
  /// with [rebaseContinue] or back out with [rebaseAbort].
  Future<GitResult<RebaseOutcome>> editAtCommit(
    RepoLocation r,
    CommitSha sha,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  });

  /// What adding the staged changes to [target] starts from, or why it cannot
  /// be done. Changes nothing.
  Future<GitResult<Addition>> readAddition(RepoLocation r, CommitSha target);

  /// Commits what is staged and folds it into the target of [addition], which
  /// keeps its message, author and date, then makes the commits after it again.
  /// Unstaged changes are put aside and back by git. A rebase that stops for
  /// anything but a conflict is aborted.
  Future<GitResult<RebaseOutcome>> addToCommit(
    RepoLocation r,
    Addition addition, {
    bool sign = false,
    String? point,
    OnRebaseEnded? onEnded,
  });

  Stream<GitProgress> clone(String url, String destination, {AuthSpec? auth});

  /// What [updateSubmodule] finds at [path].
  Future<GitResult<SubmoduleStart>> readSubmodule(RepoLocation r, String path);

  /// Creates the branch that keeps [work] in the submodule at [path].
  Future<GitResult<void>> keepSubmoduleWork(
    RepoLocation r,
    String path,
    SubmoduleWork work,
  );

  /// Updates a single submodule at [path] (`git submodule update`). When
  /// [init] is true, also registers and clones an uninitialized submodule
  /// (`--init`). Stopping it removes a clone that is not complete.
  Stream<GitProgress> updateSubmodule(
    RepoLocation r,
    String path, {
    required bool init,
    AuthSpec? auth,
  });
}
