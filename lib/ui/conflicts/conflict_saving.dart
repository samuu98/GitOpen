import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/operations/unlisted_work.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/conflicts/conflict_words.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';

enum SaveEnd {
  /// Written and staged.
  resolved,

  /// Not written: the file is not what it was when it was read.
  changedOnDisk,

  /// Written, but a side had a conflict of its own, which is next.
  nested,
  failed,
}

/// Writes the result of [draft] over the file it was read from, and stages it.
Future<({SaveEnd end, String? error})> saveConflict(
  WidgetRef ref,
  RepoLocation repo,
  String path,
  ConflictDraft draft,
) => ref
    .read(unlistedWorkProvider)
    .during(
      'Saving $path',
      repo,
      () => _saveConflict(ref, repo, path, draft),
    );

Future<({SaveEnd end, String? error})> _saveConflict(
  WidgetRef ref,
  RepoLocation repo,
  String path,
  ConflictDraft draft,
) async {
  final read = ref.read(gitReadOperationsProvider);
  final write = ref.read(gitWriteOperationsProvider);
  Uint8List resolved;
  try {
    resolved = draft.text.encode(draft.assemble());
  } on FormatException catch (error) {
    return (end: SaveEnd.failed, error: error.message);
  }
  if (draft.lastSide case final last?) {
    final side = await read.readConflictSide(
      repo,
      path,
      ours: last == Choice.ours,
    );
    if (side != null) resolved = withoutAddedNewline(resolved, side);
  }
  switch (await write.writeWorkingFile(
    repo,
    path,
    resolved,
    expected: draft.bytes,
  )) {
    case GitFailure(:final message):
      return (end: SaveEnd.failed, error: 'Failed to write file: $message');
    case GitSuccess(value: false):
      return (end: SaveEnd.changedOnDisk, error: null);
    case GitSuccess():
      draft.bytes = resolved;
  }
  if (countConflictMarkers(resolved, draft.markerSize) > 0) {
    return (end: SaveEnd.nested, error: null);
  }
  return switch (await write.stageFiles(repo, [path])) {
    GitFailure(:final message) => (
      end: SaveEnd.failed,
      error: 'Saved, but failed to stage: $message',
    ),
    GitSuccess() => (end: SaveEnd.resolved, error: null),
  };
}

/// Resolves the file of [entry] as a whole with [choice], and says whether it
/// did. Asks first when that would lose something git did not write, or stage
/// conflict markers.
Future<bool> resolveWholeFile(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  WorkingFileEntry entry,
  WholeFileChoice choice, {
  required ConflictSides sides,
  required InProgressOp? op,
}) async {
  final read = ref.read(gitReadOperationsProvider);
  final actions = ref.read(gitActionsControllerProvider);
  final path = entry.path;
  final kind = entry.unmerged ?? UnmergedKind.bothModified;
  final ours = choice == WholeFileChoice.ours;
  final keeps = choice == WholeFileChoice.disk || sideHasFile(kind, ours: ours);
  final ActionResult result;
  if (choice == WholeFileChoice.disk || keeps && !kind.hasBothSides) {
    final onDisk = kind.hasBothSides || !await _isMissing(read, repo, path);
    if (!context.mounted) return false;
    // Without a file on disk, keeping it brings one back.
    if (onDisk &&
        !await confirmMarkersLeft(
          context,
          read,
          repo,
          [entry],
          confirmLabel: 'Use it as it is',
        )) {
      return false;
    }
    result = await (kind.hasBothSides
        ? actions.markResolved(repo, path)
        : actions.keepConflictedFile(repo, path));
  } else {
    final edited = !entry.isSubmodule && await _isEdited(read, repo, path);
    if (!context.mounted) return false;
    final question = keeps
        ? replaceQuestion(path, ours ? sides.ours : sides.theirs, op)
        : deleteQuestion(path, op);
    if (edited && !await ask(context, question)) return false;
    result = await actions.takeConflictSide(
      repo,
      path,
      ours: keeps
          ? ours
          // The side that does not have the file.
          : kind == UnmergedKind.deletedByUs ||
                kind == UnmergedKind.addedByThem,
      edited: edited,
      submodule: entry.isSubmodule,
      confirmUncovered: (files) async =>
          context.mounted && await confirmUncoveredFiles(context, files),
    );
  }
  return result.outcome == ActionOutcome.success;
}

Future<bool> _isEdited(
  GitReadOperations read,
  RepoLocation repo,
  String path,
) async {
  try {
    return await read.isConflictEdited(repo, path);
  } on GitReadException {
    return true;
  }
}

Future<bool> _isMissing(
  GitReadOperations read,
  RepoLocation repo,
  String path,
) async {
  try {
    return (await read.conflictMarkersLeft(repo, [path]))[path] == null;
  } on GitReadException {
    return false;
  }
}
