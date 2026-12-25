import 'package:equatable/equatable.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The branch another one was created on, as the settings of the repository
/// have it.
final class RecordedParent extends Equatable {
  const RecordedParent(this.name, {this.base});

  final String name;

  /// Where the parent was when the child was last put on it: the commits after
  /// this one are the child's own.
  final String? base;

  @override
  List<Object?> get props => [name, base];
}

/// Branches on top of each other. The recorded parents can be edited by hand,
/// so a parent that is gone and every parent in a loop count as none.
final class BranchParents extends Equatable {
  factory BranchParents(
    Map<String, RecordedParent> recorded, {
    required Set<String> branches,
  }) {
    final known = {
      for (final MapEntry(key: name, value: parent) in recorded.entries)
        if (branches.contains(name) && branches.contains(parent.name))
          name: parent,
    };
    final looping = {
      for (final name in known.keys)
        if (_comesBack(known, name)) name,
    };
    return BranchParents._({
      for (final MapEntry(key: name, value: parent) in known.entries)
        if (!looping.contains(name)) name: parent,
    });
  }

  const BranchParents.none() : this._(const {});
  const BranchParents._(this._parents);

  final Map<String, RecordedParent> _parents;

  static bool _comesBack(Map<String, RecordedParent> parents, String name) {
    final seen = <String>{};
    for (
      var at = parents[name]?.name;
      at != null && seen.add(at);
      at = parents[at]?.name
    ) {
      if (at == name) return true;
    }
    return false;
  }

  /// The branches that have a parent.
  Iterable<String> get children => _parents.keys;

  RecordedParent? operator [](String branch) => _parents[branch];

  List<String> childrenOf(String branch) => [
    for (final MapEntry(key: name, value: parent) in _parents.entries)
      if (parent.name == branch) name,
  ]..sort(_byName);

  static int _byName(String a, String b) {
    final order = a.toLowerCase().compareTo(b.toLowerCase());
    return order != 0 ? order : a.compareTo(b);
  }

  /// Whether [branch] is [other], or stands on it.
  bool standsOn(String branch, String other) {
    for (String? at = branch; at != null; at = _parents[at]?.name) {
      if (at == other) return true;
    }
    return false;
  }

  /// The branches [branch] stands on, the nearest first.
  List<String> under(String branch) => [
    for (var at = _parents[branch]; at != null; at = _parents[at.name]) at.name,
  ];

  /// The stack [branch] is in, or null when it has neither parent nor child.
  /// Of the branch at the bottom, it is everything that stands on it.
  BranchStack? stackOf(String branch) {
    final below = under(branch);
    final trunk = below.isEmpty ? branch : below.last;
    final branches = <String>[];
    void add(String name) {
      branches.add(name);
      childrenOf(name).forEach(add);
    }

    if (below.isEmpty) {
      childrenOf(branch).forEach(add);
    } else {
      add(below.length == 1 ? branch : below[below.length - 2]);
    }
    return branches.isEmpty ? null : BranchStack(trunk, branches);
  }

  /// The stacks with two branches or more: one alone is a plain branch.
  List<BranchStack> get stacks => [
    for (final MapEntry(key: name, value: parent) in _parents.entries)
      if (!_parents.containsKey(parent.name))
        if (stackOf(name) case final stack? when stack.branches.length > 1)
          stack,
  ]..sort((a, b) => _byName(a.branches.first, b.branches.first));

  @override
  List<Object?> get props => [_parents];
}

/// A line of branches, each created on the one before.
final class BranchStack extends Equatable {
  const BranchStack(this.trunk, this.branches);

  /// What the first branch stands on. An update never moves it.
  final String trunk;

  /// Every parent comes before its children.
  final List<String> branches;

  @override
  List<Object?> get props => [trunk, branches];
}

/// A commit the parent of a branch had once and no longer has.
typedef DroppedCommit = ({String sha, String subject});

/// One branch an update moves onto the new tip of its parent.
final class StackStep extends Equatable {
  const StackStep({
    required this.branch,
    required this.parent,
    required this.base,
    required this.tip,
    this.landed = false,
    this.dropped = const [],
    this.keepsDropped = true,
  });

  final String branch;
  final String parent;

  /// The commits after this one are moved.
  final String base;

  /// Where the branch is before the update.
  final String tip;

  /// The parent already has everything the branch adds, as after a squash
  /// merge: no commit is moved.
  final bool landed;

  /// The commits before [base] that no branch would have after the move, the
  /// oldest first.
  final List<DroppedCommit> dropped;

  /// Whether the branch takes [dropped] along.
  final bool keepsDropped;

  /// The commits moved before those after [base].
  List<String> get kept => [
    if (keepsDropped)
      for (final commit in dropped) commit.sha,
  ];

  @override
  List<Object?> get props => [
    branch,
    parent,
    base,
    tip,
    landed,
    dropped,
    keepsDropped,
  ];
}

/// An update of a stack, worked out before anything changes.
final class StackPlan extends Equatable {
  const StackPlan({
    required this.branch,
    required this.trunk,
    this.steps = const [],
    this.refusal,
    this.keepsDropped = true,
  });

  /// The branch it was asked for.
  final String branch;
  final String trunk;

  /// The branches to move, every parent before its children.
  final List<StackStep> steps;

  /// Why it cannot start.
  final String? refusal;

  /// Whether the branches take along the commits their parents dropped.
  final bool keepsDropped;

  bool get canStart => refusal == null && steps.isNotEmpty;

  bool get hasDropped => steps.any((step) => step.dropped.isNotEmpty);

  @override
  List<Object?> get props => [branch, trunk, steps, refusal, keepsDropped];
}

/// What moving the branch of one [step] would do.
final class StackStepPreview {
  const StackStepPreview(
    this.step, {
    this.commits = const [],
    this.published = 0,
    this.conflicts = const ConflictsPending(),
  });

  final StackStep step;

  /// The commits made again, oldest first.
  final List<CommitInfo> commits;

  /// How many of its commits are on a server.
  final int published;
  final PreviewConflicts conflicts;

  /// The same, once git has looked for conflicts.
  StackStepPreview found(
    PreviewConflicts conflicts, {
    List<CommitInfo>? commits,
  }) => StackStepPreview(
    step,
    commits: commits ?? this.commits,
    published: published,
    conflicts: conflicts,
  );
}

final class StackPreview {
  const StackPreview(this.plan, [this.steps = const [], this.without]);

  final StackPlan plan;
  final List<StackStepPreview> steps;

  /// The same update when the commits the parents dropped are left out, if
  /// there are any.
  final StackPreview? without;
}

/// How far a stack update went.
sealed class StackProgress {
  const StackProgress();
}

/// Every branch is on the new tip of its parent.
final class StackUpdated extends StackProgress {
  const StackUpdated(this.moved, {this.untouched = const []});

  /// The branches that are not where they were, and where they are now.
  final Map<String, String> moved;

  /// The branches left as they are: they, or the ones they stand on, were
  /// renamed or deleted meanwhile.
  final List<String> untouched;
}

/// It waits at [branch] for the person.
final class StackStopped extends StackProgress {
  const StackStopped(this.branch, this.conflicts);
  final String branch;
  final List<String> conflicts;
}

/// The place of an update that is not finished, kept in the git folder.
final class StackPlace extends Equatable {
  const StackPlace({
    required this.branches,
    required this.index,
    required this.point,
    required this.head,
    this.rebasing = false,
    this.added = 0,
  });

  /// The branches it moves, in order.
  final List<String> branches;

  /// The one it is at.
  final int index;

  /// The restore point taken before it started.
  final String point;

  /// Whether the rebase of [branch] is under way. Otherwise the update waits
  /// between two branches, because that rebase ended without it.
  final bool rebasing;

  /// The commit checked out before it started.
  final String head;

  /// How many commits [branch] has that the update did not make.
  final int added;

  String get branch => branches[index];

  @override
  List<Object?> get props => [branches, index, point, rebasing, head, added];
}

/// Name of the file, in the git folder of a worktree, of an unfinished update.
const stackStateFile = 'gitopen-stack.json';

/// Branches stacked on each other: who stands on whom, and their update.
abstract interface class BranchStackOperations {
  /// Every recorded parent, by child.
  Future<Map<String, RecordedParent>> recordedParents(RepoLocation repo);

  /// The branches of [parents] that lack commits of their parent, with how
  /// many; null where this git cannot count them. [tips] is where each branch
  /// is.
  Future<Map<String, int?>> behind(
    RepoLocation repo,
    BranchParents parents,
    Map<String, CommitSha> tips,
  );

  /// Records that [branch] stands on [parent], or on none.
  Future<GitResult<void>> setParent(
    RepoLocation repo,
    String branch,
    String? parent,
  );

  /// Puts the children of [oldName] on [newName].
  Future<GitResult<void>> renamed(
    RepoLocation repo,
    String oldName,
    String newName,
  );

  /// What the children of [name] stand on once it is deleted: its own parent,
  /// or nothing. To be asked before.
  Future<Map<String, RecordedParent?>> parentsWithout(
    RepoLocation repo,
    String name,
  );

  /// Records [parents], by child.
  Future<GitResult<void>> reparent(
    RepoLocation repo,
    Map<String, RecordedParent?> parents,
  );

  /// The update of the stack [branch] is in. With [keepDropped] a branch takes
  /// along the commits its parent no longer has, when nothing else has them.
  Future<StackPlan> plan(
    RepoLocation repo,
    String branch, {
    bool keepDropped = true,
  });

  /// Paths the update in [plan] can change, for its restore point.
  Future<GitResult<List<String>>> pathsOf(RepoLocation repo, StackPlan plan);

  /// Moves the branches of [plan] one after the other, when everything is
  /// still as it was worked out. [point] is its restore point.
  Future<GitResult<StackProgress>> start(
    RepoLocation repo,
    StackPlan plan,
    String point,
  );

  /// Goes on with an update that stopped, once no rebase is in progress.
  Future<GitResult<StackProgress>> resume(RepoLocation repo);

  /// Puts every branch of an unfinished update back, and names those it left
  /// alone because they were changed or removed meanwhile.
  Future<GitResult<List<String>>> abort(RepoLocation repo);

  /// The unfinished update in the worktree of [repo], if any.
  Future<StackPlace?> place(RepoLocation repo);
}

/// Foresees the update of a stack without touching the files or the branches.
// ignore: one_member_abstracts, it is a port.
abstract interface class StackPreviewReader {
  /// First which branches move, then the same with the conflicts. [without] is
  /// the plan that leaves out what the parents dropped, foreseen next to it.
  Stream<StackPreview> foreseeStack(
    RepoLocation repo,
    StackPlan plan, {
    StackPlan? without,
  });
}

/// The branches [stacks] has on one of [names]; none when they are not known.
Future<Set<String>> childrenOf(
  BranchStackOperations? stacks,
  RepoLocation repo,
  Set<String> names,
) async => {
  if (stacks != null)
    for (final MapEntry(key: child, value: parent)
        in (await stacks.recordedParents(repo)).entries)
      if (names.contains(parent.name)) child,
};
