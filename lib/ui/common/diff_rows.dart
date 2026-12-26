import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:gitopen/application/diff/intraline_diff.dart';
import 'package:gitopen/application/diff/split_diff.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Characters of a line shown in one row. A longer line is clipped there until
/// asked for in full, and is not highlighted: both the highlighter and the
/// text layout take time by its length.
const int longDiffLine = 2000;

/// What one row shows of [line]: all of it, unless it is a long one.
@immutable
final class DiffPiece {
  const DiffPiece(
    this.line, {
    required this.start,
    required this.end,
    this.changed,
    this.clipped = false,
  });
  final DiffLine line;
  final int start;
  final int end;

  /// The part of the line to mark as changed.
  final (int, int)? changed;

  /// Whether the rest of the line is left out.
  final bool clipped;

  bool get isWhole => start == 0 && end == line.content.length;
  String get text =>
      isWhole ? line.content : line.content.substring(start, end);

  /// What a copy adds to [text] when it goes on after this row.
  String get rest {
    final content = line.content;
    if (clipped) return '${content.substring(end)}\n';
    return end == content.length ? '\n' : '';
  }
}

/// One row of a hunk: a line, two lines side by side ([left] is then the old
/// one), or the offer to show the [clipped] lines above it in full.
@immutable
final class DiffRow {
  const DiffRow(this.left, [this.right]) : clipped = const [];
  const DiffRow.clipped(this.clipped) : left = null, right = null;
  final DiffPiece? left;
  final DiffPiece? right;
  final List<DiffLine> clipped;
}

/// The rows of a hunk, all of the same height.
final class DiffRows {
  factory DiffRows(
    List<DiffLine> lines, {
    required bool split,
    required bool wordDiff,
    Set<DiffLine> inFull = const {},
  }) {
    final rows = <DiffRow>[];
    void add(DiffLine? left, DiffLine? right, (int, int)? changed) {
      final l = _pieces(left, changed, inFull);
      final r = _pieces(right, null, inFull);
      for (var i = 0; i < math.max(l.length, r.length); i++) {
        rows.add(
          DiffRow(l.elementAtOrNull(i), r.elementAtOrNull(i)),
        );
      }
      final clipped = {
        for (final piece in [...l, ...r])
          if (piece.clipped) piece.line,
      };
      if (clipped.isNotEmpty) rows.add(DiffRow.clipped(clipped.toList()));
    }

    if (split) {
      for (final row in buildSplitRows(lines)) {
        add(row.left, row.right, null);
      }
    } else {
      final changed = wordDiff
          ? _changedRanges(lines)
          : const <int, (int, int)>{};
      for (final (i, line) in lines.indexed) {
        add(line, null, changed[i]);
      }
    }
    return DiffRows._(rows, split: split);
  }

  DiffRows._(this.rows, {required this.split});
  final List<DiffRow> rows;
  final bool split;

  /// Width of the widest text on each side, in characters.
  late final int leftCells = _widest((row) => row.left);
  late final int rightCells = _widest((row) => row.right);

  int _widest(DiffPiece? Function(DiffRow row) side) {
    var widest = 0;
    for (final row in rows) {
      final piece = side(row);
      if (piece == null) continue;
      var cells = piece.end - piece.start;
      for (var i = piece.start; i < piece.end; i++) {
        final unit = piece.line.content.codeUnitAt(i);
        // Another font may draw it, up to twice as wide.
        if (unit < 0x20 || unit > 0x7e) cells++;
      }
      widest = math.max(widest, cells);
    }
    return widest;
  }

  static List<DiffPiece> _pieces(
    DiffLine? line,
    (int, int)? changed,
    Set<DiffLine> inFull,
  ) {
    if (line == null) return const [];
    final length = line.content.length;
    if (length <= longDiffLine) {
      return [DiffPiece(line, start: 0, end: length, changed: changed)];
    }
    final full = inFull.contains(line);
    final pieces = <DiffPiece>[];
    var start = 0;
    do {
      var end = math.min(start + longDiffLine, length);
      if (end < length && line.content.codeUnitAt(end) & 0xfc00 == 0xdc00) {
        end--; // Not between the halves of one character.
      }
      pieces.add(
        DiffPiece(
          line,
          start: start,
          end: end,
          changed: changed,
          clipped: !full,
        ),
      );
      start = end;
    } while (full && start < length);
    return pieces;
  }

  static Map<int, (int, int)> _changedRanges(List<DiffLine> lines) {
    final ranges = <int, (int, int)>{};
    final pairs = pairChangedLines([
      for (final (i, line) in lines.indexed)
        (
          kind: switch (line.kind) {
            DiffLineKind.addition => PairKind.addition,
            DiffLineKind.deletion => PairKind.deletion,
            DiffLineKind.context => PairKind.context,
          },
          index: i,
        ),
    ]);
    for (final MapEntry(key: i, value: j) in pairs.entries) {
      if (lines[i].kind != DiffLineKind.deletion) continue;
      final d = intralineDiff(lines[i].content, lines[j].content);
      if (d == null) continue;
      ranges[i] = (d.oldStart, d.oldEnd);
      ranges[j] = (d.newStart, d.newEnd);
    }
    return ranges;
  }
}

/// Sizes of the text of a diff in the current theme and text scale.
@immutable
final class DiffMetrics {
  const DiffMetrics._(this._style, this._scaler, this.lineHeight, this.cell);

  factory DiffMetrics.of(BuildContext context) {
    final typography = AppTypography.of(context);
    final style = DefaultTextStyle.of(context).style.merge(typography.mono);
    final scaler = MediaQuery.textScalerOf(context);
    if (_last case final last?
        when last._style == style && last._scaler == scaler) {
      return last;
    }
    final code = _measure('M' * 100, style, scaler, strutOf(style));
    final number = _measure(
      '0',
      DefaultTextStyle.of(context).style.merge(typography.monoSmall),
      scaler,
    );
    return _last = DiffMetrics._(
      style,
      scaler,
      math.max(code.height, number.height),
      code.width / 100,
    );
  }

  static DiffMetrics? _last;

  final TextStyle _style;
  final TextScaler _scaler;
  final double lineHeight;

  /// Width of one character.
  final double cell;

  /// Keeps a line at its height when another font draws part of it.
  StrutStyle get strut => strutOf(_style);

  static StrutStyle strutOf(TextStyle style) =>
      StrutStyle.fromTextStyle(style, forceStrutHeight: true);

  /// Height of one line of [style] here.
  static double heightOf(BuildContext context, TextStyle style) => _measure(
    'M',
    DefaultTextStyle.of(context).style.merge(style),
    MediaQuery.textScalerOf(context),
  ).height;

  static Size _measure(
    String text,
    TextStyle style,
    TextScaler scaler, [
    StrutStyle? strut,
  ]) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      strutStyle: strut,
    )..layout();
    final size = painter.size;
    painter.dispose();
    return size;
  }
}
