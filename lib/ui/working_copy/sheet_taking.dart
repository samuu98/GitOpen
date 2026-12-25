import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/working_copy/sheet_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_layout.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// Takes what is chosen in the sheet into the next commit, or brings it back.
class SheetTaking {
  SheetTaking(
    this._ref,
    this._repo,
    this._actions, {
    required this.onChanged,
    required this.onTaken,
  });
  final WidgetRef _ref;
  final RepoLocation _repo;
  final SheetActions _actions;

  /// The marked lines are others now.
  final VoidCallback onChanged;

  /// Called with the lines just taken, or with null for a file as a whole.
  final void Function(SheetFile file, Set<SheetLine>? lines) onTaken;

  ({String path, Set<DiffLine> lines})? _marked;

  /// Lines chosen to go together, all of one file.
  ({String path, Set<DiffLine> lines})? get marked => _marked;

  StagingState get _staging => _ref.read(stagingProvider(_repo));
  Staging get _queue => _ref.read(stagingProvider(_repo).notifier);

  /// Marks the line of [stop], or unmarks it if it was marked and not [on].
  /// Both sides of a replaced line go together.
  void mark(SheetStop stop, {bool? on}) {
    final line = stop.line;
    final file = stop.item.file!;
    if (line == null || !file.byLine) return;
    final path = stop.item.path;
    final lines = _marked?.path == path ? {..._marked!.lines} : <DiffLine>{};
    final whole = file.whole(line).map((side) => side.line);
    on ?? !lines.contains(line.line)
        ? lines.addAll(whole)
        : lines.removeAll(whole);
    _marked = lines.isEmpty ? null : (path: path, lines: lines);
  }

  void unmark() {
    if (_marked == null) return;
    _marked = null;
    onChanged();
  }

  bool isMarked(SheetFile file, SheetLine line) =>
      _marked?.path == file.path && _marked!.lines.contains(line.line);

  /// What goes with [line]: the marked lines when it is one of them, or else
  /// both sides of a replaced line, unless it is only [oneSide].
  List<SheetLine> together(
    SheetFile file,
    SheetLine line, {
    bool oneSide = false,
  }) => oneSide
      ? [line]
      : isMarked(file, line)
      ? [
          for (final other in file.changes)
            if (isMarked(file, other)) other,
        ]
      : file.whole(line);

  /// Takes what is [together] at [stop], or brings it back.
  void toggle(BuildContext context, SheetStop stop, {bool oneSide = false}) {
    final file = stop.item.file!;
    final line = stop.line;
    if (line == null || !file.byLine) return toggleFiles(context, [file]);
    final lines = together(file, line, oneSide: oneSide);
    unmark();
    takeLines(file, lines, take: !_staging.isTaken(file, line));
  }

  void toggleBlock(BuildContext context, SheetItem item, SheetBlock block) {
    final file = item.file!;
    if (!file.byLine) return toggleFiles(context, [file]);
    final lines = block.changes.toList();
    takeLines(
      file,
      lines,
      take: lines.any((line) => !_staging.isTaken(file, line)),
    );
  }

  void takeLines(SheetFile file, List<SheetLine> lines, {required bool take}) {
    final moved = {
      for (final line in lines)
        if (!_staging.isTaken(file, line)) line,
    };
    _queue.takeLines(file, lines, take: take);
    // Nothing flies while a commit is being made and takes no more.
    if (take && moved.any((line) => _staging.isTaken(file, line))) {
      onTaken(file, moved);
    }
  }

  void toggleFiles(BuildContext context, List<SheetFile> files) => unawaited(
    takeFiles(
      context,
      files,
      take: files.any((f) => _staging.takes(f) != true),
    ),
  );

  Future<void> takeFiles(
    BuildContext context,
    List<SheetFile> files, {
    required bool take,
  }) async {
    if (take &&
        files.any((file) => file.isConflicted) &&
        (!await _actions.mayTake(context, files) || !context.mounted)) {
      return;
    }
    _queue.takeFiles(files, take: take);
    if (take && files.length == 1 && _staging.takes(files.single) == true) {
      onTaken(files.single, null);
    }
  }
}
