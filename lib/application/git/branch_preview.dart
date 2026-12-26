import 'package:equatable/equatable.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

enum PreviewAction {
  merge,
  rebase,
  cherryPick,

  /// What is staged goes into a commit of the current branch: the source is
  /// HEAD and the target that commit.
  addTo,
}

/// One of the two things brought together: a branch, a commit, or HEAD while
/// it is on no branch.
final class PreviewEnd extends Equatable {
  const PreviewEnd.local(this.name) : ref = 'refs/heads/$name';
  const PreviewEnd.remote(this.name) : ref = 'refs/remotes/$name';
  const PreviewEnd.head() : name = 'the current commit', ref = 'HEAD';
  PreviewEnd.commit(CommitSha sha, {String? name})
    : name = name ?? sha.short(),
      ref = sha.value;

  /// What git is given.
  final String ref;

  /// What the person reads.
  final String name;

  bool get isLocal => ref.startsWith('refs/heads/');
  bool get isRemote => ref.startsWith('refs/remotes/');
  bool get isHead => ref == 'HEAD';
  bool get isCommit => !isLocal && !isRemote && !isHead;

  @override
  List<Object?> get props => [ref];
}

/// [source] is what was dragged, [target] what it was dropped on.
final class PreviewRequest extends Equatable {
  const PreviewRequest({
    required this.action,
    required this.source,
    required this.target,
    this.strategy = MergeStrategy.defaultStrategy,
  });

  final PreviewAction action;
  final PreviewEnd source;
  final PreviewEnd target;

  /// How to merge, when [action] is a merge.
  final MergeStrategy strategy;

  /// The end the action changes: a rebase moves the branch dragged, the other
  /// actions add to the one it was dropped on.
  PreviewEnd get changed => _movesSource ? source : target;
  PreviewEnd get other => _movesSource ? target : source;

  bool get _movesSource =>
      action == PreviewAction.rebase || action == PreviewAction.addTo;

  @override
  List<Object?> get props => [action, source, target, strategy];
}

/// Why [action] can never join these two ends, or null when it can.
String? whyNever(PreviewAction action, PreviewEnd source, PreviewEnd target) {
  final PreviewEnd(:name, :isRemote, :isCommit) = action == PreviewAction.rebase
      ? source
      : target;
  if (action == PreviewAction.addTo) return null;
  if (source == target) return 'Choose another branch.';
  if (isRemote) return '$name is on the server: only a push changes it.';
  if (isCommit) return '$name is a commit: only a branch can change.';
  return null;
}

/// Where the ends and HEAD were when a preview was worked out.
final class PreviewTips extends Equatable {
  const PreviewTips({
    required this.source,
    required this.target,
    required this.head,
    this.branch,
    this.staged = '',
  });

  final CommitSha source;
  final CommitSha target;
  final CommitSha head;

  /// Full name of the branch HEAD is on, or null when it is on none.
  final String? branch;

  /// What is staged, as git names it, when the action takes it.
  final String staged;

  @override
  List<Object?> get props => [source, target, head, branch, staged];
}

enum PreviewResult {
  /// Nothing would change.
  upToDate,

  /// The branch only goes forward to commits that exist.
  fastForward,

  /// One new commit joins the two lines.
  mergeCommit,

  /// The changes are left in the index, without a commit.
  staged,

  /// Commits are made again on another commit.
  rewritten,

  /// One commit is copied.
  picked,
}

sealed class PreviewConflicts {
  const PreviewConflicts();
}

/// Git is still looking.
final class ConflictsPending extends PreviewConflicts {
  const ConflictsPending();
}

final class NoConflicts extends PreviewConflicts {
  const NoConflicts();
}

final class ConflictsExpected extends PreviewConflicts {
  const ConflictsExpected(this.paths, {this.at, this.later = 0});
  final List<String> paths;

  /// The first commit of a rebase that stops.
  final CommitInfo? at;

  /// Commits after [at], whose conflicts depend on how that one is solved.
  final int later;
}

final class ConflictsUnknown extends PreviewConflicts {
  const ConflictsUnknown(this.reason);
  final String reason;
}

/// What a merge, a rebase or a cherry-pick would do, worked out by git without
/// touching the files, the index or the branches.
final class BranchPreview {
  const BranchPreview({
    required this.request,
    this.tips,
    this.result,
    this.refusal,
    this.conflicts = const ConflictsPending(),
    this.replayed = const [],
    this.commits = 0,
    this.mine = false,
    this.published = const {},
    this.dropped = 0,
    this.merges = 0,
    this.unrelated = false,
    this.switches = false,
    this.localChanges = false,
    this.author,
    this.commands = const [],
    this.staying = const [],
    this.moving = const [],
    this.ownOptions,
  });

  final PreviewRequest request;

  /// Null when an end is not there any more.
  final PreviewTips? tips;

  /// Null when it was refused before getting this far.
  final PreviewResult? result;

  /// Why it cannot be done as things are now, or null.
  final String? refusal;
  final PreviewConflicts conflicts;

  /// The commits that are made again, the oldest first.
  final List<CommitInfo> replayed;

  /// Commits the changed branch receives from the other one.
  final int commits;

  /// Every one of those commits was written by the person at this computer.
  final bool mine;

  /// The commits a server branch already has, among those made again.
  final Set<CommitSha> published;

  /// How many of [replayed] a server branch already has.
  int get pushed => replayed.where((c) => published.contains(c.sha)).length;

  /// Commits left out of a rebase because their changes are already there.
  final int dropped;

  /// Merge commits a rebase takes away, laying their commits on one line.
  final int merges;

  /// The two ends have no commit in common.
  final bool unrelated;

  /// The changed branch is not the current one, and is checked out first.
  final bool switches;

  /// There are uncommitted changes.
  final bool localChanges;

  /// Who a new merge commit will belong to.
  final CommitSignature? author;

  /// The arguments of each git command that will run, in order.
  final List<List<String>> commands;

  /// Other local branches on one of [replayed], which keep the old commits.
  final List<String> staying;

  /// Other local branches that a rebase takes along to the new commits, because
  /// the settings of the person say so (`rebase.updateRefs`).
  final List<String> moving;

  /// The merge options the settings give the changed branch, when what they
  /// make of a merge is not foreseen. [result] is then only a stand-in with
  /// nothing to draw.
  final String? ownOptions;

  bool get canConfirm =>
      refusal == null && result != null && result != PreviewResult.upToDate;

  BranchPreview copyWith({
    String? refusal,
    PreviewConflicts? conflicts,
    List<CommitInfo>? replayed,
    int? dropped,
    PreviewResult? result,
  }) => BranchPreview(
    request: request,
    tips: tips,
    result: result ?? this.result,
    refusal: refusal ?? this.refusal,
    conflicts: conflicts ?? this.conflicts,
    replayed: replayed ?? this.replayed,
    commits: commits,
    mine: mine,
    published: published,
    dropped: dropped ?? this.dropped,
    merges: merges,
    unrelated: unrelated,
    switches: switches,
    localChanges: localChanges,
    author: author,
    commands: commands,
    staying: staying,
    moving: moving,
    ownOptions: ownOptions,
  );
}

/// Works out what bringing two branches together would do.
abstract interface class BranchPreviewReader {
  /// First what changes, then the same with the conflicts. Cancelling the
  /// subscription stops git.
  Stream<BranchPreview> foresee(RepoLocation repo, PreviewRequest request);

  /// Where the ends of [request] are now, or null when one is gone.
  Future<PreviewTips?> tips(RepoLocation repo, PreviewRequest request);
}
