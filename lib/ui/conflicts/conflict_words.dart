import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';

/// The two sides as the cards call them: [conflictSides], with the words git
/// has for a stash turned into what they are.
ConflictSides conflictNames(
  StoppedOperation? stopped, {
  String? branch,
  ({String ours, String theirs})? labels,
}) {
  if (stopped == null && labels?.theirs == 'Stashed changes') {
    return (
      ours: branch == null
          ? const ConflictSide('Current commit', phrase: 'the current commit')
          : ConflictSide(branch),
      theirs: const ConflictSide('Stashed changes', phrase: 'your stash'),
    );
  }
  return conflictSides(stopped, branch: branch, labels: labels);
}

/// The button of [step].
String stepLabel(StoppedOperation stopped, OperationStep step) =>
    switch (step) {
      OperationStep.resume => 'Continue',
      OperationStep.skip => 'Skip commit',
      OperationStep.commitEmpty => 'Commit empty',
      OperationStep.abort => 'Abort ${stopped.label.toLowerCase()}',
    };

/// What [step] does with the commit it stopped at, in one line.
String stepLine(StoppedOperation stopped, OperationStep step) {
  final name = stopped.label.toLowerCase();
  final commit = stopped.commit == null ? 'The commit' : stopped.commitLabel;
  final after = stopped.op == InProgressOp.rebase || stopped.sequence
      ? ', then the $name goes on'
      : '';
  return switch (step) {
    OperationStep.resume => switch (stopped.op) {
      InProgressOp.merge => 'Makes the merge commit with these files',
      _ when !stopped.waiting => 'Goes on with the $name from here',
      _ when stopped.folds => 'Adds this to the commit before it$after',
      InProgressOp.revert => 'Makes the commit that undoes it$after',
      _ => 'Makes the commit again with these files$after',
    },
    OperationStep.skip => '$commit is left out$after',
    OperationStep.commitEmpty =>
      'Keeps the commit and its message, without changes$after',
    OperationStep.abort => switch (stopped.op) {
      _ when stopped.stack != null =>
        'Abort puts every branch of the stack back to where it was',
      InProgressOp.merge =>
        'Abort puts your branch and files back to how they were',
      _ => 'Abort puts your branch back to how it was before the $name',
    },
  };
}

/// Says that the operation in progress in [repo] can be taken back whole, when
/// [operations], newest first, hold the restore point of its start.
String? safetyLine(
  List<RunningOperation> operations,
  RepoLocation repo,
  StoppedOperation stopped,
) {
  // The point of a stack stays open until its last branch.
  if (stopped.stack != null) {
    return 'A safety copy of every branch was saved before the update';
  }
  // The steps of the operation have points of their own.
  final step = RegExp('^(Resolve|Continue|Skip) ');
  final start = operations
      .where(
        (operation) =>
            operation.repo?.id == repo.id &&
            operation.point != null &&
            !step.hasMatch(operation.label),
      )
      .firstOrNull;
  if (start == null ||
      start.status != OperationStatus.failed ||
      start.label.startsWith('Abort ')) {
    return null;
  }
  return switch (stopped.op) {
    InProgressOp.merge =>
      'A safety copy of both branches was saved before the merge',
    InProgressOp.rebase =>
      'A safety copy of your branch was saved before the rebase',
    InProgressOp.cherryPick =>
      'A safety copy of your branch was saved before the cherry-pick',
    InProgressOp.revert =>
      'A safety copy of your branch was saved before the revert',
    InProgressOp.none || InProgressOp.bisect => null,
  };
}

/// "one file left after this".
String leftAfterThis(int files) => switch (files) {
  0 => 'last file',
  1 => 'one file left after this',
  _ => '$files files left after this',
};

/// Whether a side has a file at a path in conflict.
bool sideHasFile(UnmergedKind kind, {required bool ours}) => switch (kind) {
  UnmergedKind.bothModified || UnmergedKind.bothAdded => true,
  UnmergedKind.bothDeleted => false,
  UnmergedKind.deletedByUs || UnmergedKind.addedByThem => !ours,
  UnmergedKind.deletedByThem || UnmergedKind.addedByUs => ours,
};

const _submodule = '160000';
const _link = '120000';
const _executable = '100755';

/// What a side has at a path, by the mode git gives it.
enum SideContent {
  nothing,
  file,
  executable,
  link,
  submodule;

  static SideContent of(WorkingFileEntry entry, {required bool ours}) {
    final kind = entry.unmerged ?? UnmergedKind.bothModified;
    if (!sideHasFile(kind, ours: ours)) return nothing;
    final stages = entry.stages;
    return switch (ours ? stages?.ours.mode : stages?.theirs.mode) {
      _submodule => submodule,
      _link => link,
      _executable => executable,
      _ => entry.isSubmodule && stages == null ? submodule : file,
    };
  }

  String get words => switch (this) {
    nothing => 'nothing',
    file => 'a file',
    executable => 'a file that can be run',
    link => 'a link',
    submodule => 'a submodule',
  };
}

/// What happened to the path of [entry], in words of its own for what git's
/// two letters do not say.
String explainConflict(WorkingFileEntry entry, ConflictSides sides) {
  final kind = entry.unmerged ?? UnmergedKind.bothModified;
  final ours = SideContent.of(entry, ours: true);
  final theirs = SideContent.of(entry, ours: false);
  final beside =
      kind == UnmergedKind.addedByUs || kind == UnmergedKind.addedByThem
      ? RegExp(r'([^/]+)~[^/]+$').firstMatch(entry.path)?.group(1)
      : null;
  final words = StringBuffer(describeConflict(kind, sides));
  if (kind.hasBothSides && ours != theirs) {
    words.write(
      ' It is ${ours.words} in ${sides.ours.phrase}, and ${theirs.words} in '
      '${sides.theirs.phrase}.',
    );
    if (entry.stages?.ours.id == entry.stages?.theirs.id) {
      words.write(' What it holds is the same.');
    }
  }
  if (ours == SideContent.link && theirs == SideContent.link) {
    words.write(' It is a link, so one of the two has to be kept.');
  }
  if (beside != null) {
    words.write(
      ' Something else has the name "$beside", often a folder, so Git wrote '
      'this file beside it.',
    );
  }
  if (ours == SideContent.submodule || theirs == SideContent.submodule) {
    words.write(
      ' A side of a submodule is one of its commits. Its folder is not moved.',
    );
  }
  return words.toString();
}
