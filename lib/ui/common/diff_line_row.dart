import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/diff_horizontal_scroll.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

/// One rendered unified-diff line: old/new line-number gutters, the +/-/space
/// prefix and the syntax-highlighted content. Shared by the commit diff view
/// and the working-copy preview pane (which use slightly different gutter
/// widths, hence the parameters).
///
/// When the piece has a changed range (word-diff mode) that substring gets a
/// stronger tint; the line is then rendered without syntax colouring so the
/// highlight stays readable.
class DiffLineRow extends StatelessWidget {
  const DiffLineRow({
    required this.piece,
    super.key,
    this.language,
    this.gutterWidth = 40,
    this.prefixWidth = 14,
  });
  final DiffPiece piece;
  final String? language;
  final double gutterWidth;
  final double prefixWidth;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final line = piece.line;
    final starts = piece.start == 0;
    final Color bg;
    final String prefix;
    switch (line.kind) {
      case DiffLineKind.addition:
        bg = palette.addedBg;
        prefix = '+';
      case DiffLineKind.deletion:
        bg = palette.removedBg;
        prefix = '-';
      case DiffLineKind.context:
        bg = Colors.transparent;
        prefix = ' ';
    }
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Line-number gutters and the +/- prefix are chrome, not code:
          // exclude them from text selection so a drag-copy yields clean code.
          SelectionContainer.disabled(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: gutterWidth,
                  child: Text(
                    starts ? line.oldLine?.toString() ?? '' : '',
                    softWrap: false,
                    textAlign: TextAlign.right,
                    style: AppTypography.of(
                      context,
                    ).monoSmall.copyWith(color: palette.fg2),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: gutterWidth,
                  child: Text(
                    starts ? line.newLine?.toString() ?? '' : '',
                    softWrap: false,
                    textAlign: TextAlign.right,
                    style: AppTypography.of(
                      context,
                    ).monoSmall.copyWith(color: palette.fg2),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: prefixWidth,
                  child: Text(
                    prefix,
                    style: AppTypography.of(
                      context,
                    ).mono.copyWith(color: palette.fg2),
                  ),
                ),
              ],
            ),
          ),
          DiffCode(spans: diffPieceSpans(piece, language, palette)),
        ],
      ),
    );
  }
}

/// The text of [piece], with its changed range marked.
List<InlineSpan> diffPieceSpans(
  DiffPiece piece,
  String? language,
  AppPalette palette,
) {
  final text = piece.text;
  final range = piece.changed;
  final start = ((range?.$1 ?? 0) - piece.start).clamp(0, text.length);
  final end = ((range?.$2 ?? 0) - piece.start).clamp(0, text.length);
  if (start >= end) return _codeSpans(piece, language, palette);
  final tint = piece.line.kind == DiffLineKind.addition
      ? palette.accentCurrent.withValues(alpha: 0.35)
      : palette.accentErr.withValues(alpha: 0.35);
  final base = TextStyle(color: palette.fg0);
  return [
    TextSpan(text: text.substring(0, start), style: base),
    TextSpan(
      text: text.substring(start, end),
      style: base.copyWith(backgroundColor: tint),
    ),
    TextSpan(text: text.substring(end), style: base),
  ];
}

List<TextSpan> _codeSpans(
  DiffPiece piece,
  String? language,
  AppPalette palette,
) => buildHighlightedSpans(
  piece.text,
  piece.isWhole ? language : null,
  baseColor: palette.fg0,
  colors: palette.syntax,
);

/// The code of a row, always one line high.
class DiffCode extends StatelessWidget {
  const DiffCode({required this.spans, super.key});
  final List<InlineSpan> spans;

  @override
  Widget build(BuildContext context) {
    // An empty text takes no part in a selection, and a copy would lose the
    // line.
    final empty = spans.every((s) => s is TextSpan && (s.text ?? '').isEmpty);
    return Text.rich(
      empty ? const TextSpan(text: ' ') : TextSpan(children: spans),
      style: AppTypography.of(context).mono,
      strutStyle: DiffMetrics.of(context).strut,
      softWrap: false,
    );
  }
}

/// Where the rows of a [HunkLines] stand in a larger diff.
typedef HunkPlace = ({
  /// From the start of the vertical scroll view.
  double top,
  DiffSelection selection,
  (int, int) key,
});

/// What stands under a line of a [HunkLines], as wide as the view.
typedef LineSlot = ({double height, Widget child});

/// How wide the old half of the side-by-side lines around a [LineSlot] is, of
/// how much they take in [all]; wider than the view, they scroll sideways.
class SplitSides extends InheritedWidget {
  const SplitSides({
    required this.old,
    required this.all,
    required super.child,
    super.key,
  });

  final double old;
  final double all;

  static SplitSides? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SplitSides>();

  @override
  bool updateShouldNotify(SplitSides oldWidget) =>
      old != oldWidget.old || all != oldWidget.all;
}

/// Draws around a line; [old] on the left of the side-by-side view.
typedef LineWrapper =
    Widget Function(DiffLine line, Widget child, {required bool old});

/// Renders a hunk's lines, with intraline highlights for paired
/// removed/added lines when the word-diff preference is on. Shared by both
/// diff views so the pairing logic lives in one place.
///
/// With a [place] it builds the lines near the viewport only.
class HunkLines extends ConsumerStatefulWidget {
  const HunkLines({
    required this.lines,
    super.key,
    this.language,
    this.gutterWidth = 40,
    this.prefixWidth = 14,
    this.roomUnder = 0,
    this.place,
    this.rows,
    this.onShowInFull,
    this.under = const {},
    this.wrapLine,
  });
  final List<DiffLine> lines;
  final String? language;
  final double gutterWidth;
  final double prefixWidth;
  /// Included in the enclosing list's calculation of the hunk height.
  static const scrollbarRoom = 10.0;
  final double roomUnder;
  final HunkPlace? place;

  /// The rows of [lines], when the owner of the diff keeps them. It then also
  /// keeps the lines to show in full, asked for with [onShowInFull].
  final DiffRows? rows;
  final ValueChanged<List<DiffLine>>? onShowInFull;

  /// By line, the very same object as in [lines].
  final Map<DiffLine, LineSlot> under;
  final LineWrapper? wrapLine;

  /// The slots right under [row], the old line's first.
  static List<LineSlot> slotsUnder(DiffRow row, Map<DiffLine, LineSlot> under) {
    if (under.isEmpty) return const [];
    final lines = row.clipped.isNotEmpty
        ? row.clipped
        : [
            for (final piece in {?row.left, ?row.right})
              // A clipped line has a row of its own below.
              if (!piece.clipped && piece.end == piece.line.content.length)
                piece.line,
          ];
    return [
      for (final line in Set<DiffLine>.identity()..addAll(lines)) ?under[line],
    ];
  }

  @override
  ConsumerState<HunkLines> createState() => _HunkLinesState();
}

class _HunkLinesState extends ConsumerState<HunkLines> {
  /// Rows built and selected together.
  static const _group = 10;

  final Set<DiffLine> _inFull = Set.identity();

  /// The selection of these lines when they are not part of a larger one.
  DiffSelection? _own;
  late DiffRows _rows;

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  void _showInFull(List<DiffLine> lines) {
    if (widget.onShowInFull case final show?) return show(lines);
    setState(() => _inFull.addAll(lines));
  }

  @override
  Widget build(BuildContext context) {
    _rows =
        widget.rows ??
        DiffRows(
          widget.lines,
          split: ref.watch(diffViewModeProvider) == DiffViewMode.sideBySide,
          wordDiff: ref.watch(wordDiffEnabledProvider),
          inFull: _inFull,
        );
    if (widget.place != null || SelectionContainer.maybeOf(context) == null) {
      return _body(context, widget.place);
    }
    final own = _own ??= DiffSelection(() => diffRowGroups(_rows, (0, 0)));
    return SelectionContainer(
      delegate: own,
      child: Builder(
        builder: (context) => _body(context, null, own: own),
      ),
    );
  }

  Widget _body(BuildContext context, HunkPlace? place, {DiffSelection? own}) {
    final metrics = DiffMetrics.of(context);
    final rows = _rows;
    final selection = place?.selection ?? own;
    final (file, hunk) = place?.key ?? (0, 0);
    final count = rows.rows.length;
    final oldWidth = _sideWidth(rows.leftCells, metrics);
    final splitWidth = oldWidth + _sideWidth(rows.rightCells, metrics) + 1;
    return DiffHorizontalScroll(
      child: Container(
        padding: EdgeInsets.only(bottom: widget.roomUnder),
        width: rows.split
            ? splitWidth
            : 24 +
                  widget.gutterWidth * 2 +
                  widget.prefixWidth +
                  rows.leftCells * metrics.cell +
                  1,
        child: WindowedColumn(
          top: place?.top,
          extents: [
            for (var from = 0; from < count; from += _group)
              rows.rows
                  .skip(from)
                  .take(_group)
                  .expand((row) => HunkLines.slotsUnder(row, widget.under))
                  .fold(
                    math.min(_group, count - from) * metrics.lineHeight,
                    (sum, slot) => sum + slot.height,
                  ),
          ],
          selectionOf: selection == null
              ? null
              : (group) => DiffRowsSelection(
                  selection,
                  (file, hunk, group),
                  () => _piecesOf(_rows, group),
                ),
          itemBuilder: (context, group) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final row
                  in rows.rows.skip(group * _group).take(_group)) ...[
                SizedBox(
                  height: metrics.lineHeight,
                  child: _row(context, row, metrics),
                ),
                for (final slot in HunkLines.slotsUnder(row, widget.under))
                  SelectionContainer.disabled(
                    key: slot.child.key,
                    child: PinnedToView(
                      child: rows.split
                          ? SplitSides(
                              old: oldWidth,
                              all: splitWidth,
                              child: slot.child,
                            )
                          : slot.child,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  double _sideWidth(int cells, DiffMetrics metrics) =>
      20 + widget.gutterWidth + cells * metrics.cell + 1;

  Widget _row(BuildContext context, DiffRow row, DiffMetrics metrics) {
    if (row.clipped.isNotEmpty) {
      return ClippedNote(
        lines: row.clipped,
        height: metrics.lineHeight,
        onTap: () => _showInFull(row.clipped),
      );
    }
    Widget wrapped(DiffPiece? piece, Widget child, {required bool old}) =>
        piece == null
        ? child
        : widget.wrapLine?.call(piece.line, child, old: old) ?? child;
    if (!_rows.split) {
      return wrapped(
        row.left,
        DiffLineRow(
          piece: row.left!,
          language: widget.language,
          gutterWidth: widget.gutterWidth,
          prefixWidth: widget.prefixWidth,
        ),
        old: false,
      );
    }
    Widget side(DiffPiece? piece, int cells, {required bool old}) => Expanded(
      flex: _sideWidth(cells, metrics).round(),
      child: wrapped(
        piece,
        _SplitCell(
          piece: piece,
          old: old,
          language: widget.language,
          gutterWidth: widget.gutterWidth,
        ),
        old: old,
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        side(row.left, _rows.leftCells, old: true),
        SizedBox(
          width: 1,
          child: ColoredBox(color: AppPalette.of(context).border),
        ),
        side(row.right, _rows.rightCells, old: false),
      ],
    );
  }
}

List<DiffPiece> _piecesOf(DiffRows rows, int group) => [
  for (final row
      in rows.rows
          .skip(group * _HunkLinesState._group)
          .take(_HunkLinesState._group)) ...[
    ?row.left,
    ?row.right,
  ],
];

/// The groups of rows a [HunkLines] selects and copies.
Iterable<(DiffRowsKey, List<DiffPiece>)> diffRowGroups(
  DiffRows rows,
  (int, int) key,
) sync* {
  for (
    var group = 0;
    group * _HunkLinesState._group < rows.rows.length;
    group++
  ) {
    yield ((key.$1, key.$2, group), _piecesOf(rows, group));
  }
}

/// Under a long line that is cut: how much is missing, and the way to see it.
class ClippedNote extends StatelessWidget {
  const ClippedNote({
    required this.lines,
    required this.height,
    required this.onTap,
    super.key,
  });
  final List<DiffLine> lines;
  final double height;
  final VoidCallback onTap;

  static final _count = NumberFormat.decimalPattern('en');

  @override
  Widget build(BuildContext context) {
    final longest = lines.map((line) => line.content.length).reduce(math.max);
    final label = 'Show full line (${_count.format(longest)} characters)';
    return SelectionContainer.disabled(
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppInteractiveSurface(
          onTap: onTap,
          semanticLabel: label,
          height: height,
          alignment: null,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: (context, visual) => Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: AppTypography.of(context).monoSmall.copyWith(
              color: AppPalette.of(context).accentRemote,
            ),
          ),
        ),
      ),
    );
  }
}

/// One side of a side-by-side row: blank where the other side has no
/// counterpart.
class _SplitCell extends StatelessWidget {
  const _SplitCell({
    required this.piece,
    required this.old,
    required this.language,
    required this.gutterWidth,
  });
  final DiffPiece? piece;
  final bool old;
  final String? language;
  final double gutterWidth;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final piece = this.piece;
    if (piece == null) {
      return ColoredBox(color: palette.bg2.withValues(alpha: 0.4));
    }
    final l = piece.line;
    final number = piece.start > 0 ? null : (old ? l.oldLine : l.newLine);
    final bg = switch (l.kind) {
      DiffLineKind.addition => palette.addedBg,
      DiffLineKind.deletion => palette.removedBg,
      DiffLineKind.context => Colors.transparent,
    };
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Gutter is chrome — excluded from selection (clean copy).
          SelectionContainer.disabled(
            child: SizedBox(
              width: gutterWidth,
              child: Text(
                number?.toString() ?? '',
                softWrap: false,
                textAlign: TextAlign.right,
                style: AppTypography.of(
                  context,
                ).monoSmall.copyWith(color: palette.fg2),
              ),
            ),
          ),
          const SizedBox(width: 8),
          DiffCode(spans: _codeSpans(piece, language, palette)),
        ],
      ),
    );
  }
}
