import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/application/working_copy/ignore_pattern.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';
import 'package:gitopen/ui/working_copy/discard_changes.dart';

enum PatchAction {
  discard('Discard'),
  stash('Stash');

  const PatchAction(this.label);
  final String label;
}

/// What a discard of [selected] does to the file, line by line.
String _whatChanges(Set<DiffLine> selected) {
  String? say(DiffLineKind kind, String one, String many) {
    const named = 3;
    const longest = 60;
    final lines = [
      for (final line in selected)
        if (line.kind == kind) line.content.trim(),
    ];
    if (lines.isEmpty) return null;
    final names = [
      for (final line in lines.take(lines.length == named + 1 ? 4 : named))
        if (line.isEmpty)
          'an empty line'
        else if (line.characters.length > longest)
          '"${line.characters.take(longest)}…"'
        else
          '"$line"',
      if (lines.length > named + 1) '${lines.length - named} more',
    ];
    final last = names.removeLast();
    return '${names.isEmpty ? '' : '${names.join(', ')} and '}$last '
        '${lines.length == 1 ? one : many}';
  }

  return [
    ?say(DiffLineKind.addition, 'goes away', 'go away'),
    ?say(DiffLineKind.deletion, 'comes back', 'come back'),
  ].join(', and ');
}

/// File and selection actions behind a working-copy row.
final class FileRowActions {
  FileRowActions(this._ref);
  final WidgetRef _ref;

  Future<void> stash(
    BuildContext context,
    RepoLocation repo,
    WorkingFileEntry entry,
  ) async {
    final msg = await promptStashFileMessage(context, 'Stash file');
    if (msg == null || !context.mounted) return;
    await _ref
        .read(gitActionsControllerProvider)
        .stashSave(
          repo,
          msg.trim(),
          includeUntracked:
              entry.workingTreeState == WorkingFileState.untracked,
          paths: [entry.path],
        );
  }

  Future<void> discardFile(
    BuildContext context,
    RepoLocation repo,
    WorkingFileEntry entry,
  ) async {
    final isUntracked = entry.workingTreeState == WorkingFileState.untracked;
    final confirmed = await ConfirmDialog.show(
      context,
      title: isUntracked ? 'Delete the new file?' : 'Discard changes?',
      body: isUntracked
          ? '"${entry.path}" is in no commit yet, and goes away from this '
                'computer. $restorePointNote'
          : 'The changes to "${entry.path}" that are not taken yet go away. '
                '$restorePointNote',
      confirmLabel: isUntracked ? 'Delete' : 'Discard',
      hold: true,
    );
    if (!confirmed || !context.mounted) return;
    await discardEntries(context, _ref, repo, [entry]);
  }

  /// Tells git to leave out [target] of the new file at [path].
  Future<void> ignore(
    BuildContext context,
    RepoLocation repo,
    String path,
    IgnoreTarget target,
  ) async {
    final pattern = ignorePattern(path, target)!;
    final file = _ref.read(gitIgnoreFileProvider);
    final points = _ref.read(restorePointsProvider);
    await _runWrite(
      repo,
      ignoreFileName,
      'Ignore',
      () => points.protect(
        repo,
        'Add $pattern to $ignoreFileName',
        const RestoreWriteSet(
          files: RestoreScope.listed,
          paths: [ignoreFileName],
          bytes: true,
        ),
        () => file.add(repo, pattern),
        confirmUncovered: (files) => confirmUncoveredFiles(context, files),
      ),
    );
  }

  Future<void> applySelection(
    BuildContext context,
    RepoLocation repo,
    FileDiff shown,
    Set<DiffLine> selected,
    PatchAction action, {
    required String what,
  }) async {
    if (selected.isEmpty) return;
    final path = shown.path;
    if (action == PatchAction.discard) {
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Discard the $what?',
        body:
            'In "$path", ${_whatChanges(selected)}. '
            '$restorePointNote',
        confirmLabel: 'Discard',
        hold: true,
      );
      if (!confirmed || !context.mounted) return;
    }

    final read = _ref.read(workingCopyPatchReaderProvider);
    final write = _ref.read(gitWriteOperationsProvider);
    final points = _ref.read(restorePointsProvider);
    await _runWrite(repo, path, action.label, () async {
      try {
        final fresh = await read(repo, path, staged: false);
        final inOrder = fresh == null || !matchesPatchDiff(shown, fresh)
            ? null
            : besideWhatIsReplaced(
                await read(repo, path, staged: true),
                fresh,
              );
        if (inOrder == null) {
          return const GitFailure(
            GitErrorKind.invalidArgument,
            patchReviewMessage,
          );
        }
        final patch = buildSelectionPatch(
          inOrder,
          selected,
          reverse: action == PatchAction.discard,
        );
        return switch (action) {
          PatchAction.discard => points.protect(
            repo,
            'Discard changes in $path',
            RestoreWriteSet.files([path]),
            () => write.discardPatch(repo, patch),
          ),
          PatchAction.stash => points.protect(
            repo,
            'Stash changes in $path',
            RestoreWriteSet.partialStash(path),
            () => write.stashPatch(
              repo,
              [patch],
              'Selected changes in $path',
              worktreePatches: [
                buildSelectionPatch(inOrder, selected, reverse: true),
              ],
            ),
          ),
        };
      } on FormatException catch (error) {
        final message = error.message == 'Select the whole hunk'
            ? error.message
            : patchReviewMessage;
        return GitFailure(GitErrorKind.invalidArgument, message);
      } on GitReadException catch (error) {
        return GitFailure(error.kind, patchReviewMessage, error.message);
      }
    });
  }

  Future<void> _runWrite(
    RepoLocation repo,
    String path,
    String label,
    Future<GitResult<void>> Function() action,
  ) async {
    final feedback = _ref.read(actionFeedbackProvider);
    final run = await _ref
        .read(actionRunnerProvider)
        .runAndRefresh<GitResult<void>>(
          key: 'working-copy:$path',
          repo: repo,
          scopes: const {RefreshScope.status, RefreshScope.workingCopy},
          action: action,
          failed: (result) => result is GitFailure<void>,
          label: label,
        );
    if (run.value case final GitFailure<void> failure) {
      feedback.showActionFailure(
        '$label failed: ${failure.message}',
        label: label,
      );
    }
  }
}
