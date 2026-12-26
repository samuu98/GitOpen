import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/common/diff_horizontal_scroll.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Draws around rows that are built together. A piece is null where its row
/// has none.
typedef RowsWrapper =
    Widget Function(List<DiffPiece?> pieces, double lineHeight, Widget rows);

/// The lines of a block with one text in each row and numbers of one side. Side
/// by side they are two strips of the same width, whatever the lines, and each
/// scrolls sideways by itself.
///
/// The numbers and the ground of the rows that are built together are drawn
/// at once, so a row costs little more than its text.
class DiffStrips extends StatelessWidget {
  const DiffStrips({
    required this.rows,
    required this.width,
    required this.place,
    required this.onShowInFull,
    super.key,
    this.language,
    this.roomUnder = 0,
    this.wrapRows,
  });
  final DiffRows rows;
  final double width;
  final HunkPlace place;
  final ValueChanged<List<DiffLine>> onShowInFull;
  final String? language;

  /// Left free under the last line, for the bar that scrolls sideways.
  final double roomUnder;
  final RowsWrapper? wrapRows;

  /// Rows built and selected together.
  static const _group = 10;
  static const _edge = 6.0;
  static const _numbers = 40.0;
  static const _marks = 14.0;

  static int _groupsOf(DiffRows rows) => (rows.rows.length / _group).ceil();

  static List<DiffPiece?> _piecesOf(DiffRows rows, int group, _Side side) => [
    for (final row in rows.rows.skip(group * _group).take(_group))
      side == _Side.right ? row.right : row.left,
  ];

  static List<_Side> _sidesOf(DiffRows rows) =>
      rows.split ? const [_Side.left, _Side.right] : const [_Side.only];

  /// The groups of rows to select and copy: one side after the other.
  static Iterable<(DiffRowsKey, List<DiffPiece>)> groupsOf(
    DiffRows rows,
    (int, int) key,
  ) sync* {
    final count = _groupsOf(rows);
    for (final (i, side) in _sidesOf(rows).indexed) {
      for (var group = 0; group < count; group++) {
        yield (
          (key.$1, key.$2, i * count + group),
          _piecesOf(rows, group, side).nonNulls.toList(),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final metrics = DiffMetrics.of(context);
    if (!rows.split) return _strip(context, metrics, _Side.only, width);
    final half = (width - 1) / 2;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: half,
          child: _strip(context, metrics, _Side.left, half),
        ),
        SizedBox(
          width: 1,
          height: rows.rows.length * metrics.lineHeight + roomUnder,
          child: ColoredBox(color: AppPalette.of(context).border),
        ),
        SizedBox(
          width: half,
          child: _strip(context, metrics, _Side.right, half),
        ),
      ],
    );
  }

  Widget _strip(
    BuildContext context,
    DiffMetrics metrics,
    _Side side,
    double room,
  ) {
    final count = rows.rows.length;
    final cells = side == _Side.right ? rows.rightCells : rows.leftCells;
    final needed = _gutterOf(side) + cells * metrics.cell + _edge + 1;
    final first = side == _Side.right ? _groupsOf(rows) : 0;
    final (file, block) = place.key;
    final strip = Container(
      width: math.max(room, needed),
      padding: EdgeInsets.only(bottom: roomUnder),
      child: WindowedColumn(
        top: place.top,
        extents: [
          for (var from = 0; from < count; from += _group)
            math.min(_group, count - from) * metrics.lineHeight,
        ],
        selectionOf: (group) => DiffRowsSelection(
          place.selection,
          (file, block, first + group),
          () => _piecesOf(rows, group, side).nonNulls.toList(),
        ),
        itemBuilder: (context, group) => _rows(context, metrics, group, side),
      ),
    );
    return needed <= room ? strip : DiffHorizontalScroll(child: strip);
  }

  double _gutterOf(_Side side) =>
      _edge + _numbers + (side == _Side.only ? _edge + _marks : 8);

  Widget _rows(
    BuildContext context,
    DiffMetrics metrics,
    int group,
    _Side side,
  ) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final pieces = _piecesOf(rows, group, side);
    final some = rows.rows.skip(group * _group).take(_group).toList();
    final strut = StrutStyle.fromTextStyle(
      typography.mono,
      height:
          metrics.lineHeight /
          MediaQuery.textScalerOf(
            context,
          ).scale(typography.mono.fontSize!),
      forceStrutHeight: true,
    );
    Widget gutter(String text, TextStyle style, TextAlign align) => Text(
      text,
      softWrap: false,
      textAlign: align,
      style: style.copyWith(color: palette.fg2),
      strutStyle: strut,
    );
    String numberOf(DiffPiece? piece) {
      if (piece == null || piece.start > 0) return '';
      final line = piece.line;
      return '${(side == _Side.left ? line.oldLine : line.newLine) ?? ''}';
    }

    final lines = CustomPaint(
      painter: _Grounds([
        for (final (i, piece) in pieces.indexed)
          switch (piece?.line.kind) {
            DiffLineKind.addition => palette.addedBg,
            DiffLineKind.deletion => palette.removedBg,
            DiffLineKind.context => null,
            null when some[i].clipped.isEmpty => palette.bg2.withValues(
              alpha: .4,
            ),
            null => null,
          },
      ], metrics.lineHeight),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(width: _edge),
          SelectionContainer.disabled(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: _numbers,
                  child: gutter(
                    pieces.map(numberOf).join('\n'),
                    typography.monoSmall,
                    TextAlign.right,
                  ),
                ),
                if (side == _Side.only) ...[
                  const SizedBox(width: _edge),
                  SizedBox(
                    width: _marks,
                    child: gutter(
                      [
                        for (final piece in pieces)
                          switch (piece?.line.kind) {
                            DiffLineKind.addition => '+',
                            DiffLineKind.deletion => '-',
                            _ => '',
                          },
                      ].join('\n'),
                      typography.mono,
                      TextAlign.left,
                    ),
                  ),
                ] else
                  const SizedBox(width: 8),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, piece) in pieces.indexed)
                  SizedBox(
                    height: metrics.lineHeight,
                    child: piece == null
                        ? _note(some[i], side, metrics)
                        : DiffCode(
                            spans: diffPieceSpans(piece, language, palette),
                          ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return wrapRows?.call(pieces, metrics.lineHeight, lines) ?? lines;
  }

  /// The way to see the lines of this side that are cut above [row].
  Widget? _note(DiffRow row, _Side side, DiffMetrics metrics) {
    final cut = [
      for (final line in row.clipped)
        if (side == _Side.only ||
            line.kind !=
                (side == _Side.left
                    ? DiffLineKind.addition
                    : DiffLineKind.deletion))
          line,
    ];
    return cut.isEmpty
        ? null
        : ClippedNote(
            lines: cut,
            height: metrics.lineHeight,
            onTap: () => onShowInFull(cut),
          );
  }
}

enum _Side { only, left, right }

/// The ground of each row, across the whole strip.
class _Grounds extends CustomPainter {
  const _Grounds(this.colors, this.height);
  final List<Color?> colors;
  final double height;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (i, color) in colors.indexed) {
      if (color == null) continue;
      canvas.drawRect(
        Rect.fromLTWH(0, i * height, size.width, height),
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_Grounds old) =>
      height != old.height || !listEquals(colors, old.colors);
}
