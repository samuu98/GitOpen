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

/// Asks about only the files the parent repository can discard. [inConflict]
/// is supplied for Discard all, even if only one file remains.
Future<void> discardEntries(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  List<WorkingFileEntry> entries, {
  int? inConflict,
}) async {
  final blocked = <String>{};
  final switched = <String>{};
  final untracked = <String>[];
  final tracked = <String>[];
  final folders = <String>[];
  for (final e in entries) {
    if (e.isSubmodule) {
      (e.submoduleCommitOnly ? switched : blocked).add(e.path);
    } else if (e.workingTreeState != WorkingFileState.untracked) {
      tracked.add(e.path);
    } else if (e.path.endsWith('/')) {
      folders.add(e.path);
    } else {
      untracked.add(e.path);
    }
  }
  // Status also abbreviates ordinary untracked folders with a slash. Only
  // nested repositories keep that slash when git lists individual files.
  if (folders.isNotEmpty) {
    final files = await ref.read(untrackedFilesReaderProvider)(repo, folders);
    if (!context.mounted) return;
    for (final path in files) {
      if (path.endsWith('/')) {
        blocked.add(path);
      } else {
        untracked.add(path);
      }
    }
  }
  final paths = [...tracked, ...untracked];
  final notices = <String>[];
  if (blocked.isNotEmpty) {
    notices.add(
      'Changed submodules and nested repositories cannot be discarded here — '
      'open ${blocked.join(', ')} to discard changes.',
    );
  }
  if (switched.isNotEmpty) {
    notices.add(
      'Discard leaves submodules at their current commit — '
      'open ${switched.join(', ')} to switch commits.',
    );
  }
  final stays = notices.join(' ');
  if (paths.isEmpty) {
    if (stays.isNotEmpty) {
      ref
          .read(actionFeedbackProvider)
          .showActionFailure(stays, label: 'Discard', repo: repo);
    }
    return;
  }
  final single = inConflict == null && paths.length == 1 && stays.isEmpty;
  final deleting = untracked.isNotEmpty;
  final confirmed = single
      ? await ConfirmDialog.show(
          context,
          title: deleting ? 'Delete the new file?' : 'Discard changes?',
          body: deleting
              ? '"${paths.single}" is in no commit yet, and goes away '
                    'from this computer. $restorePointNote'
              : 'The changes to "${paths.single}" that are not taken yet '
                    'go away. $restorePointNote',
          confirmLabel: deleting ? 'Delete' : 'Discard',
          hold: true,
        )
      : await _confirmMany(
          context,
          tracked.length,
          untracked.length,
          stays,
          inConflict,
        );
  if (!confirmed || !context.mounted) return;
  final write = ref.read(gitWriteOperationsProvider);
  // A file can become a repository while the question is open. Check the
  // whole selection before saving a restore point or changing the first file.
  final check = await write.undiscardablePaths(repo);
  if (!context.mounted) return;
  final feedback = ref.read(actionFeedbackProvider);
  switch (check) {
    case GitFailure(:final message):
      feedback.showActionFailure(message, label: 'Discard', repo: repo);
      return;
    case GitSuccess(:final value):
      final changed = value.where((name) {
        if (!name.endsWith('/')) return paths.contains(name);
        return paths.any((path) => '$path/'.startsWith(name));
      }).toList();
      if (changed.isNotEmpty) {
        feedback.showActionFailure(
          'The files changed after they were listed. Nothing was discarded. '
          'Review ${changed.join(', ')}.',
          label: 'Discard',
          repo: repo,
        );
        return;
      }
  }
  final run = await ref
      .read(actionRunnerProvider)
      .runAndRefresh<GitResult<void>>(
        key: 'working-copy:discard:${paths.join(',')}',
        repo: repo,
        scopes: const {RefreshScope.status, RefreshScope.workingCopy},
        label: 'Discard',
        failed: (result) => result is GitFailure<void>,
        action: () => ref.read(restorePointsProvider).protect(
          repo,
          paths.length == 1
              ? 'Discard ${paths.single}'
              : 'Discard ${paths.length} files',
          RestoreWriteSet.files(paths),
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
    feedback.showActionFailure(
      'Discard failed: ${failure.message}',
      label: 'Discard',
    );
  }
}

Future<bool> _confirmMany(
  BuildContext context,
  int trackedCount,
  int untrackedCount,
  String stays,
  int? inConflict,
) {
  String files(int count, String kind) =>
      '$count $kind${count == 1 ? 'file' : 'files'}';
  final body = [
    if (stays.isNotEmpty) stays,
    if (trackedCount > 0) 'The changes to ${files(trackedCount, '')} go away.',
    if (untrackedCount > 0)
      'Deletes ${files(untrackedCount, 'new ')} that no commit has.',
    if (inConflict == 1) 'The file in conflict stays as it is.',
    if (inConflict != null && inConflict > 1)
      'The $inConflict files in conflict stay as they are.',
    'What is already taken for the next commit stays.',
    restorePointNote,
  ].join(' ');
  final all = inConflict != null && stays.isEmpty;
  return ConfirmDialog.show(
    context,
    title: all ? 'Discard all changes not taken yet?' : 'Discard changes?',
    body: body,
    confirmLabel: all ? 'Discard all' : 'Discard',
    hold: true,
  );
}
