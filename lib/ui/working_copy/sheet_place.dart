import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

extension SheetFold on SheetFile {
  // A capped diff can omit even the first hunk.
  int get changedLines => truncated
      ? (staged?.linesAdded ?? 0) +
            (staged?.linesDeleted ?? 0) +
            (unstaged?.linesAdded ?? 0) +
            (unstaged?.linesDeleted ?? 0)
      : lineCount;

  bool get startsFolded => changedLines > 400;
}

/// Where someone was in the sheet of a repository, for when they come back.
class SheetPlace {
  double offset = 0;

  /// The file or folder at the top, and how far it was scrolled out.
  ({String path, double out})? top;

  /// What the keys act on: a line, or the header of the file or folder.
  ({String path, DiffLine? line})? cursor;
  final Map<String, bool> folded = {};
  final Set<String> closedFolders = {};

  /// Heights of what is not made of lines, once shown.
  final Map<String, double> tails = {};

  /// Heights of the files when their lines were last read, for until they are
  /// read again.
  final Map<String, double> heights = {};

  bool closed(SheetFile file) => folded[file.path] ?? file.startsFolded;
}

final sheetPlaceProvider = Provider.family<SheetPlace, RepoLocation>(
  (_, _) => SheetPlace(),
);

/// A file, or a folder, with its place in a list that scrolls.
abstract interface class Placed {
  String get path;
  double get top;
  double get height;

  /// Whether what is under its name is still being read.
  bool get isComing;
}

/// The index of the one of [items] at [offset], or of the nearest.
int placedAt(List<Placed> items, double offset) {
  var low = 0;
  var high = math.max(0, items.length - 1);
  while (low < high) {
    final middle = (low + high) ~/ 2;
    if (items[middle].top + items[middle].height > offset) {
      high = middle;
    } else {
      low = middle + 1;
    }
  }
  return low;
}

/// How far what is at the top of the screen, [pixels] down among [before], has
/// moved now that the list is [now].
double movedSince(
  List<Placed> before,
  List<Placed> now,
  double pixels,
) {
  if (pixels <= 0 || before.isEmpty) return 0;
  var from = placedAt(before, pixels);
  // The lines of a file whose name is not whole on the screen are coming: what
  // stays where it is is the file after them.
  if (before[from].isComing && pixels > before[from].top) from++;
  for (var i = from; i < before.length; i++) {
    final old = before[i];
    final here = i < now.length && now[i].path == old.path
        ? now[i]
        : now.where((item) => item.path == old.path).firstOrNull;
    if (here != null) return here.top - old.top;
  }
  return 0;
}
