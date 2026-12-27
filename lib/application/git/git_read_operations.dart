import 'dart:collection';
import 'dart:typed_data';

import 'package:gitopen/application/git/bisect_state.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/reflog_entry.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';

/// Default byte cap for [GitReadOperations.getFileBytes] — image previews
/// above this render an explicit "too large" state instead of loading.
const int kFilePreviewMaxBytes = 20 * 1024 * 1024;

/// Typed failure surfaced by [GitReadOperations]: a classified [kind] plus
/// git's own message. Implementations translate their transport errors into
/// this so infrastructure exception types (and the spawned argv) never reach
/// application or UI code — `toString` is safe to show to the user as-is.
final class GitReadException implements Exception {
  const GitReadException(this.kind, this.message);
  final GitErrorKind kind;
  final String message;

  @override
  String toString() => message;
}

class CommitQuery {
  const CommitQuery({
    this.skip,
    this.take,
    this.refSpec,
    this.refs,
    this.grep,
    this.author,
    this.touchingContent,
    this.after,
    this.before,
    this.verifySignature = false,
  });
  final int? skip;
  final int? take;
  final String? refSpec;
  final List<String>? refs;

  /// Whether to ask git for each commit's GPG signature status (`%G?`).
  ///
  /// Off by default because `%G?` makes git **verify** every commit's
  /// signature, which costs seconds on a history with signed commits whose
  /// public keys are not available locally. Only views that actually display
  /// the signature (the commit details panel) set this; the commit graph —
  /// which loads hundreds of commits and never shows the status — leaves it
  /// off so the log returns promptly.
  final bool verifySignature;

  /// Filter to commits whose message matches this pattern, case-insensitively
  /// (`git log --grep=<v> --regexp-ignore-case`).  Null disables the filter.
  final String? grep;

  /// Filter to commits authored by a matching author name/email
  /// (`git log --author=<v>`).  Null disables the filter.
  final String? author;

  /// Filter to commits that add or remove an occurrence of this string in any
  /// changed file — git's "pickaxe" search (`git log -S<v>`).  Null disables
  /// the filter.
  final String? touchingContent;

  /// Committer timestamps from [after] inclusive to [before] exclusive.
  final DateTime? after;
  final DateTime? before;
}

/// Server branches read up to the time limit: there can be more.
final class CutBranches extends UnmodifiableListView<Branch> {
  CutBranches(super.source);
}

abstract interface class GitReadOperations {
  Future<BisectState?> getBisectState(RepoLocation repo);

  Future<RepoStatus> getStatus(RepoLocation repo);
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query);

  /// Where the worktree is now, for an action that rewrites its history.
  Future<HistoryState> getHistory(RepoLocation repo);

  /// Whether [sha] can be replayed on its parent with every commit after it:
  /// it is in [history], and there is no merge from it on.
  Future<bool> canReplay(
    RepoLocation repo,
    CommitSha sha,
    HistoryState history,
  );

  /// How many commits in `onto..HEAD` of [history] the upstream of its branch
  /// already has; null without an upstream.
  Future<({String upstream, int commits})?> countPublished(
    RepoLocation repo,
    CommitSha onto,
    HistoryState history,
  );

  /// Whether a full ref or commit ID resolves to a commit.
  Future<bool> commitExists(RepoLocation repo, String ref);

  /// A remote-tracking branch containing this commit, if known locally.
  Future<String?> publishedOn(RepoLocation repo, CommitSha sha);

  /// Local branch tips unreachable from any remote-tracking branch.
  Future<Set<String>> unpublishedTips(RepoLocation repo);

  /// Returns the full commit message (subject + body) for a single sha.
  /// Bulk [getCommits] intentionally omits the body to keep the graph load
  /// linear in commit count; details views call this on demand.
  Future<String?> getCommitFullMessage(RepoLocation repo, CommitSha sha);

  /// Local branches only (`refs/heads`) — always fast.
  Future<List<Branch>> getLocalBranches(RepoLocation repo);

  /// Ahead/behind per local branch vs its upstream (short name -> pair).
  /// Empty for branches in sync or without an upstream. Computed separately
  /// from [getLocalBranches] (it's slower) so the fast branch load isn't held.
  Future<Map<String, ({int ahead, int behind})>> localBranchDivergence(
    RepoLocation repo,
  );

  /// Remote tracking branches (`refs/remotes`).  May time out on repos
  /// with very large unpruned remote ref sets — implementations are
  /// expected to return whatever partial list they got, as [CutBranches],
  /// rather than hang.
  Future<List<Branch>> getRemoteBranches(RepoLocation repo);

  /// The name of the branch [remote] starts from, as it was when it was
  /// cloned. Null when that is not known here.
  Future<String?> getDefaultBranch(RepoLocation repo, String remote);

  /// Convenience: locals + remotes concatenated.  Kept for callers that
  /// want the full list and are happy waiting for both.
  Future<List<Branch>> getBranches(RepoLocation repo);
  Future<List<Tag>> getTags(RepoLocation repo);

  /// The remotes with their branches, taken from [branches] when what
  /// [getRemoteBranches] gives was asked for already.
  Future<List<Remote>> getRemotes(
    RepoLocation repo, {
    Future<List<Branch>>? branches,
  });
  Future<List<Stash>> getStashes(RepoLocation repo);

  /// Patch stored in the commit [stash], parsed through the normal diff model.
  Future<DiffResult> getStashDiff(RepoLocation repo, CommitSha stash);

  /// HEAD's reflog, newest first (`git reflog`), capped at [limit] entries.
  /// An empty/unborn repository yields an empty list.
  Future<List<ReflogEntry>> getReflog(RepoLocation repo, {int limit = 100});

  /// All worktrees of the repository (`git worktree list`), the main
  /// checkout first.
  Future<List<Worktree>> getWorktrees(RepoLocation repo);

  /// Submodules registered in the superproject (`git submodule status`).
  /// Empty output (no submodules) yields an empty list.
  Future<List<Submodule>> getSubmodules(RepoLocation repo);

  /// Reads a diff for [spec]. [ignoreWhitespace] maps to git's `-w` and must
  /// stay false for working-copy staging flows whose patches need exact lines.
  /// Git is stopped when [cancel] completes, and the read then fails.
  Future<DiffResult> getDiff(
    RepoLocation repo,
    DiffSpec spec, {
    bool ignoreWhitespace = false,
    Future<void>? cancel,
  });

  /// The files a commit changed against its first parent, with their line
  /// counts and without reading the patch: the hunks are empty.
  /// Git is stopped when [cancel] completes, and the read then fails.
  Future<List<FileDiff>> getCommitFiles(
    RepoLocation repo,
    CommitSha sha, {
    Future<void>? cancel,
  });

  /// Like [getDiff] but restricted to a single [path] and NEVER capped —
  /// backs the "Load full diff" action on a truncated file.
  Future<DiffResult> getDiffForFile(
    RepoLocation repo,
    DiffSpec spec,
    String path, {
    bool ignoreWhitespace = false,
  });

  /// Entries of [sha]'s tree at [path] (`git ls-tree -l`). With [recursive]
  /// every blob under [path] is listed with its full relative path and tree
  /// rows are omitted (`ls-tree -r`) — the shape `buildFileTree` folds.
  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  });

  /// Symmetric divergence between two commits
  /// (`git rev-list --left-right --count a...b`): `left` = commits
  /// reachable only from [a], `right` = only from [b].
  Future<({int left, int right})> countDivergence(
    RepoLocation repo,
    CommitSha a,
    CommitSha b,
  );

  /// Per-line authorship for [path] (`git blame --porcelain`).  When [at] is
  /// given, blames the file as of that revision instead of the working tree.
  Future<List<BlameLine>> getBlame(
    RepoLocation repo,
    String path, {
    CommitSha? at,
  });

  /// Raw bytes of [path] at [revision]. Files larger than [maxBytes] return
  /// `exists`+size with null bytes (render an explicit "too large" state).
  /// A path with no blob at [revision] — added/deleted diff sides, a root
  /// commit's parent, unborn HEAD — returns [FileContent.missing], not an
  /// error.
  Future<FileContent> getFileBytes(
    RepoLocation repo,
    FileRevision revision,
    String path, {
    int maxBytes = kFilePreviewMaxBytes,
  });

  /// The bytes on disk at [relativePath] (relative to `repo.path`), conflict
  /// markers included, or null when there is no regular file there.
  Future<Uint8List?> readWorkingFile(RepoLocation repo, String relativePath);

  /// Details of [op], which is in progress.
  Future<StoppedOperation> getStoppedOperation(
    RepoLocation repo,
    InProgressOp op,
  );

  /// What our or their side has at the conflicted [path], as committed, or
  /// null when it cannot be read.
  Future<Uint8List?> readConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  });

  /// Characters git puts in the conflict markers of [path].
  Future<int> conflictMarkerSize(RepoLocation repo, String path);

  /// How many lines of each of the conflicted [paths] are conflict markers;
  /// null for a path that is not on disk.
  Future<Map<String, int?>> conflictMarkersLeft(
    RepoLocation repo,
    List<String> paths,
  );

  /// Whether the file at the conflicted [path] holds something git did not
  /// write there. True as well when that cannot be told.
  Future<bool> isConflictEdited(RepoLocation repo, String path);
}
