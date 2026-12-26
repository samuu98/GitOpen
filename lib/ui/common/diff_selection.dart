import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:gitopen/ui/common/diff_rows.dart';

/// Place of some rows in the whole diff: file, hunk, rows.
typedef DiffRowsKey = (int, int, int);

/// The selection of a diff. A copy takes its text from the lines and not from
/// the widgets: rows out of view may not be built, and a clipped line is
/// copied in full.
final class DiffSelection extends StaticSelectionContainerDelegate {
  DiffSelection(this.rows);

  /// Every group of rows in order, with what it shows.
  final Iterable<(DiffRowsKey, List<DiffPiece>)> Function() rows;
  final Map<DiffRowsKey, DiffRowsSelection> _built = {};
  bool _all = false;

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    _all = event is SelectAllSelectionEvent;
    return super.dispatchSelectionEvent(event);
  }

  @override
  SelectedContent? getSelectedContent() {
    final groups = rows().toList();
    var first = 0;
    var last = groups.length - 1;
    if (!_all) {
      bool selected((DiffRowsKey, List<DiffPiece>) group) =>
          _built[group.$1]?.value.hasSelection ?? false;
      first = groups.indexWhere(selected);
      if (first < 0) return super.getSelectedContent();
      last = groups.lastIndexWhere(selected);
    }
    final text = StringBuffer();
    for (final (key, pieces) in groups.getRange(first, last + 1)) {
      final part = _all ? null : _built[key]?.selectedText;
      if (part != null) {
        text.write(part);
        continue;
      }
      for (final piece in pieces) {
        text
          ..write(piece.text)
          ..write(piece.rest);
      }
    }
    final copied = '$text';
    return SelectedContent(
      plainText: copied.endsWith('\n')
          ? copied.substring(0, copied.length - 1)
          : copied,
    );
  }
}

/// The selection of the built rows of one group, one text for each piece.
final class DiffRowsSelection extends StaticSelectionContainerDelegate {
  DiffRowsSelection(this._diff, this._key, this.pieces) {
    _diff._built[_key] = this;
  }

  final DiffSelection _diff;
  final DiffRowsKey _key;
  final List<DiffPiece> Function() pieces;

  /// Null when nothing here is selected.
  String? get selectedText {
    if (!value.hasSelection) return null;
    final pieces = this.pieces();
    if (pieces.length != selectables.length) {
      return getSelectedContent()?.plainText;
    }
    final text = StringBuffer();
    for (final (i, selectable) in selectables.indexed) {
      final range = selectable.getSelection();
      if (range == null) continue;
      final from = math.min(range.startOffset, range.endOffset);
      final to = math.max(range.startOffset, range.endOffset);
      final shown = pieces[i].text;
      text.write(
        shown.substring(
          math.min(from, shown.length),
          math.min(to, shown.length),
        ),
      );
      if (to >= selectable.contentLength) text.write(pieces[i].rest);
    }
    return '$text';
  }

  @override
  void dispose() {
    if (_diff._built[_key] == this) _diff._built.remove(_key);
    super.dispose();
  }
}
