import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';
import 'package:gitopen/ui/working_copy/discard_changes.dart';

enum PatchAction {
  stage('Stage'),
  unstage('Unstage'),
  discard('Discard'),
  stash('Stash');

  const PatchAction(this.label);
  final String label;
}

Iterable<String> unstagePaths(WorkingFileEntry entry) sync* {
  if (entry.indexState == WorkingFileState.renamed && entry.oldPath != null) {
    yield entry.oldPath!;
  }
  yield entry.path;
}

/// File and selection actions behind a working-copy row.
final class FileRowActions {
  FileRowActions(this._ref);
  final WidgetRef _ref;

  Future<void> toggleStage(
    BuildContext context,
    RepoLocation repo,
    WorkingFileEntry entry, {
    required bool isStaged,
  }) async {
    final git = _ref.read(gitReadOperationsProvider);
    if (!isStaged &&
        !await confirmMarkersLeft(
          context,
          git,
          repo,
          [entry],
          confirmLabel: 'Stage anyway',
        )) {
      return;
    }
    if (!context.mounted) return;
    final write = _ref.read(gitWriteOperationsProvider);
    return _runWrite(
      repo,
      entry.path,
      isStaged ? 'Unstage' : 'Stage',
      () => isStaged
          ? write.unstageFiles(repo, unstagePaths(entry).toList())
          : write.stageFiles(repo, [entry.path]),
    );
  }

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
      title: isUntracked ? 'Delete untracked file?' : 'Discard changes?',
      body: isUntracked
          ? 'The file "${entry.path}" is untracked and will be removed '
                'from disk. $restorePointNote'
          : 'Local edits to "${entry.path}" will be lost and the file will '
                'be restored to its committed state. $restorePointNote',
      confirmLabel: isUntracked ? 'Delete' : 'Discard',
      dangerous: true,
    );
    if (!confirmed || !context.mounted) return;
    await discardEntries(context, _ref, repo, [entry]);
  }

  Future<void> applySelection(
    BuildContext context,
    RepoLocation repo,
    FileDiff shown,
    Set<DiffLine> selected,
    PatchAction action, {
    bool byLines = false,
    bool inline = false,
  }) async {
    if (selected.isEmpty) return;
    final path = shown.path;
    if (action == PatchAction.discard) {
      final selection = inline
          ? 'hunk'
          : 'selected ${byLines ? 'lines' : 'hunks'}';
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Discard $selection?',
        body:
            'Local edits in the $selection from "$path" will be lost. '
            '$restorePointNote',
        confirmLabel: inline ? 'Discard hunk' : 'Discard',
        dangerous: true,
      );
      if (!confirmed || !context.mounted) return;
    }

    final read = _ref.read(workingCopyPatchReaderProvider);
    final write = _ref.read(gitWriteOperationsProvider);
    final points = _ref.read(restorePointsProvider);
    await _runWrite(repo, path, action.label, () async {
      try {
        final fresh = await read(
          repo,
          path,
          staged: action == PatchAction.unstage,
        );
        if (fresh == null || !matchesPatchDiff(shown, fresh)) {
          return const GitFailure(
            GitErrorKind.invalidArgument,
            patchReviewMessage,
          );
        }
        final patch = buildSelectionPatch(
          fresh,
          selected,
          reverse:
              action == PatchAction.unstage || action == PatchAction.discard,
        );
        // Applying to the index checks its preimage. Check the source
        // worktree again just before handing the patch to the index writer.
        if (action == PatchAction.stage &&
            fresh != await read(repo, path, staged: false)) {
          return const GitFailure(
            GitErrorKind.invalidArgument,
            patchReviewMessage,
          );
        }
        return switch (action) {
          PatchAction.stage => write.stagePatch(repo, patch),
          PatchAction.unstage => write.unstagePatch(repo, patch),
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
                buildSelectionPatch(fresh, selected, reverse: true),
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
