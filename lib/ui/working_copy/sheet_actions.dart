import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/discard_changes.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// What can be done to the files and lines of the sheet, besides taking them.
class SheetActions {
  SheetActions(this._ref, this._repo) : _actions = FileRowActions(_ref);
  final WidgetRef _ref;
  final RepoLocation _repo;
  final FileRowActions _actions;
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
    Future<void> Function(SheetFile file) action,
  ) => _alone(() async {
    final now = await _ref
        .read(changesProvider(_repo).notifier)
        .read(file.path);
    if (now != null && context.mounted) await action(now);
  });

  Future<void> _alone(Future<void> Function() action) async {
    if (_busy) return;
    _busy = true;
    try {
      await _ref.read(stagingProvider(_repo).notifier).settled;
      await action();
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
    final chosen = {for (final line in lines) line.line};
    return _act(context, file, (now) async {
      final selected = onlyOnDisk(
        now,
        now.changes.where((line) => chosen.contains(line.line)),
      ).toSet();
      await _actions.applySelection(
        context,
        _repo,
        now.unstaged!,
        selected,
        action,
        what: block ? 'block' : (selected.length == 1 ? 'line' : 'lines'),
      );
    });
  }

  Future<void> stashFile(BuildContext context, SheetFile file) => _act(
    context,
    file,
    (now) => _actions.stash(context, _repo, now.entries.last),
  );

  Future<void> discardFile(BuildContext context, SheetFile file) => _act(
    context,
    file,
    (now) => _actions.discardFile(context, _repo, now.entries.last),
  );

  Future<void> discardAll(BuildContext context) => _alone(() async {
    if (!context.mounted) return;
    final files = _ref.read(changesProvider(_repo)).value ?? const [];
    await confirmAndDiscardAll(context, _ref, _repo, [
      for (final file in files)
        for (final entry in file.entries)
          if (entry.workingTreeState != WorkingFileState.unmodified) entry,
    ]);
  });

  void openHistory(SheetFile file) =>
      openFileHistory(_ref, _repo, file.path, committedPath: file.oldPath);
}
