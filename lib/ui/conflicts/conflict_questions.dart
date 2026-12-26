import 'package:flutter/widgets.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';

/// A question of [ConfirmDialog].
typedef ConflictQuestion = ({String title, String body, String confirm});

/// What a restore point taken during [op] is worth.
String conflictPointNote(InProgressOp? op) => op == InProgressOp.rebase
    ? 'This cannot be undone. A restore point keeps a copy of your files, but '
          'the state of a rebase cannot be put back.'
    : 'You can undo this for 30 days, from Activity too. Ignored files and the '
          'contents of submodules are not covered.';

String _resolvedNote(List<String> resolved) => switch (resolved.length) {
  0 => 'No file was resolved yet.',
  1 => '1 file already resolved is lost: ${resolved.single}.',
  final count =>
    '$count files already resolved are lost: ${shortList(resolved)}.',
};

List<String> _unsavedNote(List<String> unsaved) => [
  if (unsaved.isNotEmpty)
    'What you typed and did not save is lost: ${shortList(unsaved)}.',
];

/// Files of [unsaved] have text that was typed and not saved.
ConflictQuestion abortQuestion(
  StoppedOperation stopped, {
  List<String> unsaved = const [],
}) {
  final name = stopped.label.toLowerCase();
  final dropped = 'Every change made since the $name started is dropped';
  return (
    title: 'Abort the $name?',
    body: [
      if (stopped.op == InProgressOp.merge)
        'Your branch and files go back to how they were before the merge.'
      else
        'Your branch goes back to where it was before the $name.',
      _resolvedNote(stopped.resolved),
      ..._unsavedNote(unsaved),
      if (stopped.op == InProgressOp.merge)
        '$dropped.'
      else
        '$dropped, with the commits it made.',
      conflictPointNote(stopped.op),
      if (stopped.sequence) 'The list of the commits to come is not kept.',
    ].join('\n\n'),
    confirm: 'Abort $name',
  );
}

ConflictQuestion skipQuestion(
  StoppedOperation stopped, {
  List<String> unsaved = const [],
}) => (
  title: 'Skip this commit?',
  body: [
    '${stopped.commitLabel}\nis left out of the result.',
    _resolvedNote(stopped.resolved),
    ..._unsavedNote(unsaved),
    conflictPointNote(stopped.op),
    if (stopped.sequence) 'The list of the commits to come is not kept.',
  ].join('\n\n'),
  confirm: 'Skip commit',
);

/// Asked before the edited file at [path] becomes the version of [side].
ConflictQuestion replaceQuestion(
  String path,
  ConflictSide side,
  InProgressOp? op,
) => (
  title: 'Replace your edits?',
  body:
      '"$path" is not as Git left it. The version of ${side.phrase} replaces '
      'the whole file.\n\n${conflictPointNote(op)}',
  confirm: 'Replace file',
);

/// Asked before the edited file at [path] is deleted.
ConflictQuestion deleteQuestion(String path, InProgressOp? op) => (
  title: 'Delete your edits?',
  body:
      '"$path" is not as Git left it, and it is deleted with your edits.'
      '\n\n${conflictPointNote(op)}',
  confirm: 'Delete file',
);

/// Asked before a side takes the place of what the user wrote in the result.
const typedQuestion = (
  title: 'Replace what you wrote?',
  body: 'What you wrote for this conflict is replaced by the side you keep.',
  confirm: 'Replace it',
);

/// Asks [question]; Cancel has the focus.
Future<bool> ask(BuildContext context, ConflictQuestion question) =>
    ConfirmDialog.show(
      context,
      title: question.title,
      body: question.body,
      confirmLabel: question.confirm,
      dangerous: true,
    );

/// Whether the files of [entries] can be staged: asks when one in conflict
/// still has conflict markers, or is not on disk.
Future<bool> confirmMarkersLeft(
  BuildContext context,
  GitReadOperations git,
  RepoLocation repo,
  Iterable<WorkingFileEntry> entries, {
  required String confirmLabel,
}) async {
  final paths = [
    for (final entry in entries)
      if (entry.workingTreeState == WorkingFileState.conflicted &&
          !entry.isSubmodule)
        entry.path,
  ];
  if (paths.isEmpty) return true;
  final List<String> lines;
  try {
    lines = [
      for (final MapEntry(key: path, value: count)
          in (await git.conflictMarkersLeft(repo, paths)).entries)
        if (count == null)
          '$path: not on disk, so it is staged as deleted'
        else if (count > 0)
          '$path: $count conflict ${count == 1 ? 'marker' : 'markers'}',
    ];
  } on GitReadException catch (error) {
    if (!context.mounted) return false;
    return ask(context, (
      title: 'Stage without checking?',
      body: 'Could not look for conflict markers: ${error.message}',
      confirm: confirmLabel,
    ));
  }
  if (lines.isEmpty) return true;
  if (!context.mounted) return false;
  return ask(context, (
    title: 'These conflicts are not solved',
    body:
        'Staging tells Git they are, and what is there now gets committed:'
        '\n\n${shortList(lines, separator: '\n')}',
    confirm: confirmLabel,
  ));
}
