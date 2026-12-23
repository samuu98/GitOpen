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

  /// Overwrites the working-tree file at [relativePath] (relative to `r.path`)
  /// with [content], creating it if absent.  Used by the in-app merge editor
  /// to write a resolved file back before staging it.  Writes the string's
  /// bytes verbatim (UTF-8) so the caller controls line endings.
  Future<GitResult<void>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    String content,
  );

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

  /// Resolves a conflicted [path] wholesale with
  /// `git checkout --ours|--theirs -- <path>`, followed by staging it.
  Future<GitResult<void>> takeConflictSide(
    RepoLocation r,
    String path, {
    required bool ours,
  });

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
  Future<GitResult<void>> deleteBranch(
    RepoLocation r,
    String name, {
    bool force = false,
    bool remote = false,
  });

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

  /// `git fetch <remote> <refspec>` - fetches one explicit refspec, e.g.
  /// `'+pull/42/head:refs/heads/pr/42'` to materialise a GitHub PR head as a
  /// (force-updated) local branch.
  Stream<GitProgress> fetchRefspec(
    RepoLocation r,
    String remote,
    String refspec, {
    AuthSpec? auth,
  });

  Stream<GitProgress> pull(
    RepoLocation r,
    PullStrategy strategy, {
    AuthSpec? auth,
  });

  /// Pushes [ref], a full branch or tag ref, to the same ref on [remote].
  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool forceWithLease = false,
    bool pushTags = false,
    AuthSpec? auth,
  });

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
  Future<GitResult<CommitSha>> mergeContinue(RepoLocation r);

  /// Dry-run check: does merging [ref] into HEAD produce conflicts?
  /// Implemented with `git merge-tree` so the working tree is not touched.
  Future<GitResult<MergePreview>> previewMerge(RepoLocation r, String ref);

  Future<GitResult<CherryPickOutcome>> cherryPick(
    RepoLocation r,
    CommitSha sha,
  );
  Future<GitResult<void>> cherryPickAbort(RepoLocation r);
  Future<GitResult<CommitSha>> cherryPickContinue(RepoLocation r);

  Future<GitResult<RevertOutcome>> revert(RepoLocation r, CommitSha sha);
  Future<GitResult<void>> revertAbort(RepoLocation r);
  Future<GitResult<CommitSha>> revertContinue(RepoLocation r);

  Future<GitResult<void>> reset(RepoLocation r, CommitSha to, ResetMode mode);

  Future<GitResult<RebaseOutcome>> rebase(RepoLocation r, String upstream);

  /// Runs a non-interactive *interactive* rebase: replays [plan] onto [onto]
  /// using a scripted todo list, with no editor prompts. [plan] lists the
  /// commits in their desired FINAL order, OLDEST-FIRST (git todo order);
  /// `squash`/`fixup` fold a commit into the entry above it, `drop` removes it.
  /// Returns the same [RebaseOutcome] variants as [rebase].
  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    CommitSha onto,
    List<RebaseTodoEntry> plan,
  );

  Future<GitResult<void>> rebaseAbort(RepoLocation r);
  Future<GitResult<CommitSha>> rebaseContinue(RepoLocation r);
  Future<GitResult<void>> rebaseSkip(RepoLocation r);

  /// Rewrites the message of [sha] (which must be reachable from HEAD and
  /// not the root commit) via a scripted `rebase -i`, replaying the commits
  /// after it. Conflict-bearing like [rebase].
  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
  );

  /// Starts a scripted `rebase -i` that pauses at [sha] (todo `edit`) so the
  /// user can amend it; returns [RebaseStoppedForEdit] once paused. Finish
  /// with [rebaseContinue] or back out with [rebaseAbort].
  Future<GitResult<RebaseOutcome>> editAtCommit(RepoLocation r, CommitSha sha);

  Stream<GitProgress> clone(String url, String destination, {AuthSpec? auth});

  /// Updates a single submodule at [path] (`git submodule update`). When
  /// [init] is true, also registers and clones an uninitialized submodule
  /// (`--init`).
  Future<GitResult<void>> updateSubmodule(
    RepoLocation r,
    String path, {
    bool init = true,
  });

  /// Updates every submodule in the superproject (`git submodule update`,
  /// no path). When [init] is true, uninitialized submodules are registered
  /// and cloned first (`--init`).
  Future<GitResult<void>> updateAllSubmodules(
    RepoLocation r, {
    bool init = true,
  });
}
