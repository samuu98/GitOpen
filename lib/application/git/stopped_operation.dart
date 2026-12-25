import 'package:equatable/equatable.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';

enum InProgressOp { none, merge, cherryPick, rebase, revert, bisect }

/// What the user can do with a [StoppedOperation].
enum OperationStep { resume, skip, commitEmpty, abort }

/// The merge, rebase, cherry-pick or revert that waits for the user.
final class StoppedOperation extends Equatable {
  const StoppedOperation({
    required this.op,
    this.commit,
    this.subject = '',
    this.onto,
    this.name,
    this.waiting = false,
    this.folds = false,
    this.empty = false,
    this.sequence = false,
    this.resolved = const [],
    this.start,
    this.paths = const [],
    this.stack,
  });

  final InProgressOp op;

  /// The commit merged, picked, reverted or replayed when it stopped, and the
  /// first line of its message. Null when it stopped between two commits.
  final CommitSha? commit;
  final String subject;

  /// The commit a rebase replays on.
  final CommitSha? onto;

  /// A branch or tag at [onto], or at the commit merged.
  final String? name;

  /// Whether git still has to make a commit out of [commit]. False at an
  /// `edit` stop, where it is made already.
  final bool waiting;

  /// Whether [commit] goes into the one before it instead of on its own.
  final bool folds;

  /// Whether nothing is staged against HEAD.
  final bool empty;

  /// Whether a cherry-pick or revert has more than one commit.
  final bool sequence;

  /// Files that were in conflict and are not any more.
  final List<String> resolved;

  /// Where HEAD goes back to on abort, when that is not where it is.
  final CommitSha? start;

  /// Files the commits of a [sequence] still to come can change.
  final List<String> paths;

  /// The update of a stack this rebase is one step of.
  final StackPlace? stack;

  /// `rebase --continue` drops a commit without changes and says nothing, so
  /// that is a choice of its own.
  List<OperationStep> get steps => [
    if (waiting && empty) ...[
      OperationStep.skip,
      if (!folds) OperationStep.commitEmpty,
    ] else ...[
      OperationStep.resume,
      if (waiting) OperationStep.skip,
    ],
    OperationStep.abort,
  ];

  String get label => switch (op) {
    _ when stack != null => 'Stack update',
    InProgressOp.merge => 'Merge',
    InProgressOp.cherryPick => 'Cherry-pick',
    InProgressOp.revert => 'Revert',
    InProgressOp.rebase => 'Rebase',
    InProgressOp.bisect => 'Bisect',
    InProgressOp.none => '',
  };

  /// The stopped commit as the user knows it.
  String get commitLabel => '${commit?.short() ?? ''} $subject'.trim();

  /// What the operation waits for, when no file is in conflict.
  String get summary {
    final at = commit == null ? '' : ' at $commitLabel';
    if (stack case final stack? when !stack.rebasing) {
      final added = stack.added == 1 ? '1 commit' : '${stack.added} commits';
      return '$label paused at ${stack.branch}. Continue moves it and the '
          'branches after it, abort puts all of them back.'
          '${stack.added == 0 ? '' : ' ${stack.branch} has $added that the '
                    'update did not make: undo the abort to get them back.'}';
    }
    return switch (op) {
      InProgressOp.merge => 'Merge in progress: ready to be committed.',
      _ when waiting && empty =>
        '$label stopped$at: nothing is left to commit.',
      _ when waiting => '$label stopped$at: no conflicts left.',
      _ => '$label paused$at. Change what you need, then continue.',
    };
  }

  @override
  List<Object?> get props => [
    op,
    commit,
    subject,
    onto,
    name,
    waiting,
    folds,
    empty,
    sequence,
    resolved,
    start,
    paths,
    stack,
  ];
}

/// One side of a conflict, named for what it is.
final class ConflictSide extends Equatable {
  const ConflictSide(this.title, {String? phrase, this.detail = ''})
    : phrase = phrase ?? title;

  final String title;

  /// [title] inside a sentence.
  final String phrase;
  final String detail;

  String get label => detail.isEmpty ? title : '$title ($detail)';

  @override
  List<Object?> get props => [title, phrase, detail];
}

/// [name] cut to fit a button.
String shortSideName(String name) =>
    name.length <= 20 ? name : '${name.substring(0, 19)}…';

typedef ConflictSides = ({ConflictSide ours, ConflictSide theirs});

/// Names what git calls "ours" and "theirs". Without an [operation], only the
/// labels git wrote in the file say it.
ConflictSides conflictSides(
  StoppedOperation? operation, {
  String? branch,
  ({String ours, String theirs})? labels,
}) {
  final current = branch == null
      ? const ConflictSide('Current commit', phrase: 'the current commit')
      : ConflictSide(branch, detail: 'current branch');
  ConflictSide named(CommitSha? commit, String detail) {
    if (operation?.name case final name?) {
      return ConflictSide(name, detail: detail);
    }
    final short = commit?.short() ?? '';
    return ConflictSide(
      'Commit $short'.trim(),
      phrase: 'commit $short'.trim(),
      detail: detail,
    );
  }

  return switch (operation) {
    StoppedOperation(op: InProgressOp.rebase) => (
      ours: named(operation.onto, 'what your commits are rebased onto'),
      theirs: ConflictSide(
        'Your commit',
        phrase: 'your commit',
        detail: operation.commitLabel,
      ),
    ),
    StoppedOperation(op: InProgressOp.merge) => (
      ours: current,
      theirs: named(operation.commit, 'being merged'),
    ),
    StoppedOperation(op: InProgressOp.cherryPick) => (
      ours: current,
      theirs: ConflictSide(
        'Picked commit',
        phrase: 'the picked commit',
        detail: operation.commitLabel,
      ),
    ),
    StoppedOperation(op: InProgressOp.revert) => (
      ours: current,
      theirs: ConflictSide(
        'Reverted result',
        phrase: 'the reverted result',
        detail: 'without ${operation.commitLabel}',
      ),
    ),
    _ => (
      ours: switch (labels?.ours) {
        null || '' => const ConflictSide(
          'Current version',
          phrase: 'the current version',
        ),
        final label => ConflictSide(label),
      },
      theirs: switch (labels?.theirs) {
        null || '' => const ConflictSide(
          'Incoming changes',
          phrase: 'the incoming changes',
        ),
        final label => ConflictSide(label),
      },
    ),
  };
}

/// What happened to a path in conflict.
String describeConflict(UnmergedKind kind, ConflictSides sides) {
  final ours = sides.ours.phrase;
  final theirs = sides.theirs.phrase;
  return switch (kind) {
    UnmergedKind.bothModified => 'Changed in both $ours and $theirs.',
    UnmergedKind.bothAdded => 'Added in both $ours and $theirs.',
    UnmergedKind.bothDeleted => 'Deleted or renamed in both $ours and $theirs.',
    UnmergedKind.deletedByUs =>
      'Deleted in $ours, changed or renamed in $theirs.',
    UnmergedKind.deletedByThem =>
      'Deleted in $theirs, changed or renamed in $ours.',
    UnmergedKind.addedByUs => 'Only $ours has a file with this name.',
    UnmergedKind.addedByThem => 'Only $theirs has a file with this name.',
  };
}
