import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// Discards working-tree changes for the supplied entries.
///
/// Untracked files cannot be checkout-restored, so they go through
/// `git clean`; tracked files use `git checkout -- <paths>`. Returns true
/// when the operation completed without errors.
Future<bool> discardEntries(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  List<WorkingFileEntry> entries,
) async {
  final untracked = <String>[];
  final tracked = <String>[];
  for (final e in entries) {
    if (e.workingTreeState == WorkingFileState.untracked) {
      untracked.add(e.path);
    } else {
      tracked.add(e.path);
    }
  }
  final write = ref.read(gitWriteOperationsProvider);
  final run = await ref
      .read(actionRunnerProvider)
      .runAndRefresh<GitResult<void>>(
        key: 'working-copy:discard:${entries.map((e) => e.path).join(',')}',
        repo: repo,
        scopes: const {RefreshScope.status, RefreshScope.workingCopy},
        label: 'Discard',
        failed: (result) => result is GitFailure<void>,
        action: () => ref.read(restorePointsProvider).protect(
          repo,
          entries.length == 1
              ? 'Discard ${entries.single.path}'
              : 'Discard ${entries.length} files',
          RestoreWriteSet.files([...tracked, ...untracked]),
          () async {
            if (tracked.isNotEmpty) {
              final result = await write.discardChanges(repo, tracked);
              if (result is GitFailure<void>) return result;
            }
            if (untracked.isNotEmpty) {
              final result = await write.cleanUntracked(repo, untracked);
              if (result is GitFailure<void>) return result;
            }
            return const GitSuccess<void>(null);
          },
          confirmUncovered: (files) => confirmUncoveredFiles(context, files),
        ),
      );
  if (run.value case final GitFailure<void> failure) {
    ref
        .read(actionFeedbackProvider)
        .showActionFailure(
          'Discard failed: ${failure.message}',
          label: 'Discard',
        );
  }
  return run.status == ActionRunStatus.succeeded;
}

Future<void> confirmAndDiscardAll(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  List<WorkingFileEntry> entries, {
  required int inConflict,
}) async {
  final untrackedCount = entries
      .where((e) => e.workingTreeState == WorkingFileState.untracked)
      .length;
  final trackedCount = entries.length - untrackedCount;
  String files(int count, String kind) =>
      '$count $kind${count == 1 ? 'file' : 'files'}';
  final body = [
    if (trackedCount > 0) 'The changes to ${files(trackedCount, '')} go away.',
    if (untrackedCount > 0)
      'Deletes ${files(untrackedCount, 'new ')} that no commit has.',
    if (inConflict == 1) 'The file in conflict stays as it is.',
    if (inConflict > 1) 'The $inConflict files in conflict stay as they are.',
    'What is already taken for the next commit stays.',
    restorePointNote,
  ].join(' ');
  final confirmed = await ConfirmDialog.show(
    context,
    title: 'Discard all changes not taken yet?',
    body: body,
    confirmLabel: 'Discard all',
    hold: true,
  );
  if (!confirmed || !context.mounted) return;
  await discardEntries(context, ref, repo, entries);
}
