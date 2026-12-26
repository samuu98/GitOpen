import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/application/working_copy/ignore_pattern.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/discard_changes.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// What can be done to the files and lines of the sheet, besides taking them.
class SheetActions {
  SheetActions(this._ref, this._repo)
    : _actions = FileRowActions(_ref),
      _feedback = _ref.read(actionFeedbackProvider);
  final WidgetRef _ref;
  final RepoLocation _repo;
  final FileRowActions _actions;

  /// Also for when the sheet has gone with its last change.
  final ActionFeedback _feedback;
  bool _busy = false;

  /// Whether [files] can be taken: asks about the conflicts nobody solved.
  Future<bool> mayTake(BuildContext context, List<SheetFile> files) =>
      confirmMarkersLeft(
        context,
        _ref.read(gitReadOperationsProvider),
        _repo,
        files.expand((file) => file.entries),
        confirmLabel: 'Take anyway',
      );

  /// The lines of [file] on disk that are not in the next commit, which is
  /// what a stash or a discard works on.
  Iterable<DiffLine> onlyOnDisk(SheetFile file, Iterable<SheetLine> lines) {
    if (!file.canPatch) return const [];
    final staging = _ref.read(stagingProvider(_repo));
    return lines
        .where((line) => !staging.isTaken(file, line))
        .map((line) => line.source)
        .nonNulls;
  }

  /// Runs [action] on [file] as it is once git has all that was taken so far.
  Future<void> _act(
    BuildContext context,
    SheetFile file,
    String label,
    Future<void> Function(SheetFile file) action,
  ) => _alone(label, () async {
    if (!context.mounted) return sayGone(label);
    final now = await _ref
        .read(changesProvider(_repo).notifier)
        .read(file.path);
    if (now == null || !context.mounted) return sayGone(label);
    await action(now);
  });

  /// What was chosen is not there any more.
  void sayGone(String label) => _feedback.showActionFailure(
    '$label failed: $patchReviewMessage',
    label: label,
  );

  Future<void> _alone(String label, Future<void> Function() action) async {
    if (_busy) return;
    _busy = true;
    try {
      await _ref.read(stagingProvider(_repo).notifier).settled;
      await action();
    } on Object catch (error) {
      // Nobody waits for it.
      _feedback.showActionFailure('$label failed: $error', label: label);
    } finally {
      _busy = false;
    }
  }

  Future<void> patch(
    BuildContext context,
    SheetFile file,
    Iterable<SheetLine> lines,
    PatchAction action, {
    required bool block,
  }) {
    final staging = _ref.read(stagingProvider(_repo));
    final chosen = {
      for (final line in lines)
        if (!staging.isTaken(file, line)) line.line,
    };
    return _act(context, file, action.label, (now) async {
      if (action == PatchAction.discard) {
        final modules = now.entries.where((e) => e.isSubmodule).toList();
        if (modules.isNotEmpty) {
          return discardEntries(context, _ref, _repo, modules);
        }
      }
      final selected = onlyOnDisk(
        now,
        now.changes.where((line) => chosen.contains(line.line)),
      ).toSet();
      if (selected.isEmpty || selected.length != chosen.length) {
        return sayGone(action.label);
      }
      final whole = now.whole(
        now.changes.firstWhere((line) => chosen.contains(line.line)),
      );
      final isLine =
          chosen.length == 1 ||
          chosen.length == whole.length &&
              whole.every((side) => chosen.contains(side.line));
      await _actions.applySelection(
        context,
        _repo,
        now.unstaged!,
        selected,
        action,
        what: block ? 'block' : (isLine ? 'line' : 'lines'),
      );
    });
  }

  Future<void> stashFile(BuildContext context, SheetFile file) => _act(
    context,
    file,
    PatchAction.stash.label,
    (now) => _actions.stash(context, _repo, now.entries.last),
  );

  Future<void> discardFile(BuildContext context, SheetFile file) => _act(
    context,
    file,
    PatchAction.discard.label,
    (now) => _actions.discardFile(context, _repo, now.entries.last),
  );

  Future<void> ignore(
    BuildContext context,
    SheetFile file,
    IgnoreTarget target, {
    String? folder,
  }) => _act(context, file, 'Ignore', (now) async {
    // It can have been taken meanwhile, and then the line changes nothing.
    if (!now.isUntracked || folder != null && !now.path.startsWith(folder)) {
      return sayGone('Ignore');
    }
    await _actions.ignore(context, _repo, folder ?? now.path, target);
  });

  Future<void> discardAll(
    BuildContext context,
  ) => _alone(PatchAction.discard.label, () async {
    if (!context.mounted) return;
    final files = _ref.read(changesProvider(_repo)).value ?? const [];
    await discardEntries(
      context,
      _ref,
      _repo,
      [
        for (final file in files)
          if (!file.isConflicted)
            for (final entry in file.entries)
              if (entry.workingTreeState != WorkingFileState.unmodified) entry,
      ],
      inConflict: files.where((file) => file.isConflicted).length,
    );
  });

  void openHistory(SheetFile file) =>
      openFileHistory(_ref, _repo, file.path, committedPath: file.oldPath);
}
