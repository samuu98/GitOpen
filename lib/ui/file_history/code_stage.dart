import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gitopen/application/file_history/line_transition.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Pixels a row is built beyond each edge of the viewport.
const _margin = 150.0;

/// Above the first line and below the last.
const _padding = 12.0;

/// The code of one version. Given another version, it turns into it: lines
/// that arrive or leave grow and shrink, the others move to their place.
///
/// Still, it is the whole text and can be selected; on the move it builds only
/// the rows in view.
class CodeStage extends StatefulWidget {
  const CodeStage({
    required this.lines,
    required this.before,
    required this.path,
    required this.scroll,
    super.key,
  });

  final List<String> lines;

  /// The version before, whose lines are not marked as new. Null marks none.
  final List<String>? before;
  final String path;

  /// Of the vertical scroll view.
  final ScrollController scroll;

  @override
  State<CodeStage> createState() => _CodeStageState();
}

class _CodeStageState extends State<CodeStage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status.isCompleted) setState(_settle);
    });
  late Animation<double> _progress = _clock;
  final ScrollController _across = ScrollController();

  late DiffRows _rows;
  late List<(DiffRowsKey, List<DiffPiece>)> _groups;
  late final DiffSelection _selection = DiffSelection(() => _groups);

  /// Tells the texts on show apart, so a selection never outlives its own.
  int _version = 0;

  /// The movement under way, or null when the code is still.
  _Movement? _movement;
  int _ids = 0;

  /// Rows built for [_movement].
  Set<int> _built = const {};

  /// The widget of each line on the move, by its id: a line that goes on into
  /// the next version needs no new one.
  Map<int, ({DiffLine line, int start, Widget row})> _moved = const {};

  /// While nobody scrolled, the code follows the changes.
  bool _follows = true;
  double _lineHeight = 0;

  @override
  void initState() {
    super.initState();
    _read();
    widget.scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showChange());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _progress = _clock.drive(
      CurveTween(curve: AppMotion.of(context).rearrangeCurve),
    );
    _lineHeight = DiffMetrics.of(context).lineHeight;
  }

  @override
  void didUpdateWidget(CodeStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.lines, widget.lines) &&
        identical(oldWidget.before, widget.before)) {
      return;
    }
    final movement = _movement;
    final shown =
        movement?.lines ??
        [
          for (final piece in _pieces)
            MovingLine(_ids++, piece, from: 1, to: 1),
        ];
    _read();
    final next = turnTowards(
      shown,
      movement == null ? 1 : _progress.value,
      _pieces.toList(),
      textOf: (piece) => piece.text,
      nextId: () => _ids++,
    );
    final duration = AppMotion.of(context).rearrange;
    if (duration == Duration.zero ||
        next.every((line) => line.from == 1 && line.to == 1)) {
      _clock.stop();
      _settle();
      return;
    }
    _move(next);
    unawaited(_clock.animateTo(1, duration: duration));
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_onScroll);
    _clock.dispose();
    _across.dispose();
    _selection.dispose();
    super.dispose();
  }

  Iterable<DiffPiece> get _pieces => _rows.rows.map((row) => row.left!);

  void _read() {
    final before = widget.before;
    final was = before == null ? null : matchLines(before, widget.lines);
    final lines = [
      for (final (i, line) in widget.lines.indexed)
        DiffLine(
          kind: was != null && was[i] < 0
              ? DiffLineKind.addition
              : DiffLineKind.context,
          content: line,
        ),
    ];
    _rows = DiffRows(
      lines,
      split: false,
      wordDiff: false,
      inFull: Set.identity()
        ..addAll(lines.where((line) => line.content.length > longDiffLine)),
    );
    _groups = diffRowGroups(_rows, (0, 0)).toList();
    _version++;
  }

  void _settle() {
    _movement = null;
    _built = const {};
    _moved = const {};
    WidgetsBinding.instance.addPostFrameCallback((_) => _showChange());
  }

  void _move(List<MovingLine<DiffPiece>> lines) {
    _clock.value = 0;
    final position = widget.scroll.positions.singleOrNull;
    // What the reader is looking at stays where it is: the first line in view
    // that stays, unless the text is at its top.
    int? anchor;
    final places = _Places(lines);
    if (position != null && position.pixels > 0) {
      // A movement by itself would fight with this one.
      if (position.isScrollingNotifier.value) widget.scroll.jumpTo(_offset);
      for (
        var i = places.at(0, (position.pixels - _padding) / _lineHeight);
        i < lines.length;
        i++
      ) {
        if (lines[i].from > 0 && lines[i].to > 0) {
          anchor = i;
          break;
        }
      }
    }
    _movement = _Movement(lines, places, anchor);
    _built = _inView();
  }

  double get _offset => widget.scroll.offset;

  void _onScroll() {
    if (!_showing) _follows = false;
    if (_movement == null || !mounted) return;
    final needed = _inView();
    if (_built.containsAll(needed)) return;
    // The place may change while the frame is laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _movement != null) {
        setState(() => _built = _built.union(needed));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Rows of the movement in view now or at its end.
  Set<int> _inView() {
    final movement = _movement!;
    final position = widget.scroll.positions.singleOrNull;
    final height = position?.viewportDimension ?? 0;
    final now = _clock.isAnimating ? _progress.value : 0.0;
    final places = movement.places;
    final offset = (position?.pixels ?? 0) - _padding;
    final anchor = movement.anchor;
    final moved = anchor == null
        ? 0.0
        : (places.top(anchor, 1) - places.top(anchor, now)) * _lineHeight;
    final last = math.max(
      -_padding,
      places.total(1) * _lineHeight + _padding - height,
    );
    Iterable<int> between(double progress, double offset) sync* {
      final end = (offset + height + _margin) / _lineHeight;
      for (
        var i = places.at(progress, (offset - _margin) / _lineHeight);
        i < movement.lines.length && places.top(i, progress) < end;
        i++
      ) {
        // What is still too small to see is left out: there can be thousands.
        if (movement.lines[i].at(progress) > 0) yield i;
      }
    }

    return {
      ...between(now, offset),
      ...between(1, (offset + moved).clamp(-_padding, last)),
    };
  }

  bool _showing = false;

  /// Brings the first change into view, when none is and nobody scrolled.
  void _showChange() {
    final position = widget.scroll.positions.singleOrNull;
    if (!mounted || !_follows || _movement != null || position == null) return;
    int? nearest;
    for (final (i, piece) in _pieces.indexed) {
      if (piece.line.kind != DiffLineKind.addition) continue;
      final top = _padding + i * _lineHeight;
      if (top >= position.pixels &&
          top + _lineHeight <= position.pixels + position.viewportDimension) {
        return;
      }
      nearest ??= i;
    }
    if (nearest == null) return;
    final target =
        (_padding + nearest * _lineHeight - position.viewportDimension / 3)
            .clamp(0, position.maxScrollExtent)
            .toDouble();
    final motion = AppMotion.of(context);
    _showing = true;
    if (motion.rearrange == Duration.zero) {
      position.jumpTo(target);
      _showing = false;
      return;
    }
    unawaited(
      position
          .animateTo(
            target,
            duration: motion.rearrange,
            curve: motion.rearrangeCurve,
          )
          .whenComplete(() => _showing = false),
    );
  }

  @override
  Widget build(BuildContext context) {
    final metrics = DiffMetrics.of(context);
    final movement = _movement;
    final cells = math.max(_rows.leftCells, movement?.cells ?? 0);
    return LayoutBuilder(
      builder: (context, room) {
        final width = math.max(room.maxWidth, 62 + cells * metrics.cell + 1);
        return SelectionArea(
          child: SelectionContainer(
            delegate: _selection,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: Scrollbar(
                controller: widget.scroll,
                thumbVisibility: true,
                notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
                child: Scrollbar(
                  controller: _across,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _across,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: width,
                      height: room.maxHeight,
                      child: SingleChildScrollView(
                        controller: widget.scroll,
                        padding: const EdgeInsets.symmetric(
                          vertical: _padding,
                        ),
                        child: movement == null
                            ? _still(metrics)
                            : _moving(context, movement),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _still(DiffMetrics metrics) => WindowedColumn(
    key: ValueKey(_version),
    top: _padding,
    extents: [
      for (final (_, pieces) in _groups) pieces.length * metrics.lineHeight,
    ],
    selectionOf: (group) {
      final (key, pieces) = _groups[group];
      return DiffRowsSelection(_selection, key, () => pieces);
    },
    itemBuilder: (context, group) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final piece in _groups[group].$2)
          SizedBox(height: metrics.lineHeight, child: _row(piece)),
      ],
    ),
  );

  Widget _moving(BuildContext context, _Movement movement) {
    final built = _built.toList()..sort();
    final before = _moved;
    _moved = {
      for (final i in built)
        if (movement.lines[i] case MovingLine(:final id, line: final piece))
          id: switch (before[id]) {
            final row?
                when row.start == piece.start && row.line == piece.line =>
              row,
            _ => (
              line: piece.line,
              start: piece.start,
              row: KeyedSubtree(key: ValueKey(id), child: _row(piece)),
            ),
          },
    };
    return ExcludeSemantics(
      child: SelectionContainer.disabled(
        child: _MovingRows(
          movement: movement,
          built: built,
          progress: _progress,
          lineHeight: _lineHeight,
          ground: AppPalette.of(context).bg1,
          position: widget.scroll.position,
          children: [
            for (final (:row, line: _, start: _) in _moved.values) row,
          ],
        ),
      ),
    );
  }

  Widget _row(DiffPiece piece) => DiffLineRow(
    piece: piece,
    language: languageForPath(widget.path),
    gutterWidth: 0,
    prefixWidth: 38,
  );
}

/// The lines of one movement.
final class _Movement {
  _Movement(this.lines, this.places, this.anchor);

  final List<MovingLine<DiffPiece>> lines;
  final _Places places;

  /// The line that keeps its place in the window.
  final int? anchor;

  /// Width of the widest line, in characters.
  late final int cells = lines.fold(
    0,
    (widest, line) => math.max(widest, line.line.end - line.line.start),
  );
}

/// Where each line is, in lines from the top.
final class _Places {
  _Places(List<MovingLine<DiffPiece>> lines)
    : _from = Float64List(lines.length + 1),
      _to = Float64List(lines.length + 1) {
    for (final (i, line) in lines.indexed) {
      _from[i + 1] = _from[i] + line.from;
      _to[i + 1] = _to[i] + line.to;
    }
  }

  final Float64List _from;
  final Float64List _to;

  double top(int index, double progress) =>
      _from[index] + (_to[index] - _from[index]) * progress;

  double total(double progress) => top(_from.length - 1, progress);

  /// The line at [place], or the nearest.
  int at(double progress, double place) {
    var low = 0;
    var high = math.max(0, _from.length - 2);
    while (low < high) {
      final middle = (low + high) >> 1;
      top(middle + 1, progress) > place ? high = middle : low = middle + 1;
    }
    return low;
  }
}

/// Lays out and paints a movement, without building anything on the way.
class _MovingRows extends MultiChildRenderObjectWidget {
  const _MovingRows({
    required this.movement,
    required this.built,
    required this.progress,
    required this.lineHeight,
    required this.ground,
    required this.position,
    required super.children,
  });

  final _Movement movement;

  /// The line of each child.
  final List<int> built;
  final Animation<double> progress;
  final double lineHeight;
  final Color ground;
  final ScrollPosition position;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMovingRows(this);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMovingRows renderObject,
  ) => renderObject.update(this);
}

class _RowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderMovingRows extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _RowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _RowParentData> {
  _RenderMovingRows(this._widget);

  _MovingRows _widget;
  void update(_MovingRows widget) {
    if (attached && widget.progress != _widget.progress) {
      _widget.progress.removeListener(markNeedsLayout);
      widget.progress.addListener(markNeedsLayout);
    }
    if (widget.movement != _widget.movement) _anchorTop = null;
    _widget = widget;
    markNeedsLayout();
  }

  /// Where the anchor was in the last layout.
  double? _anchorTop;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _RowParentData) {
      child.parentData = _RowParentData();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _widget.progress.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _widget.progress.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void performLayout() {
    final _MovingRows(:movement, :progress, :lineHeight, :position) = _widget;
    final places = movement.places;
    final row = BoxConstraints.tightFor(
      width: constraints.maxWidth,
      height: lineHeight,
    );
    var child = firstChild;
    for (final i in _widget.built) {
      child!.layout(row);
      (child.parentData! as _RowParentData).offset = Offset(
        0,
        places.top(i, progress.value) * lineHeight,
      );
      child = childAfter(child);
    }
    if (movement.anchor case final anchor?) {
      final top = places.top(anchor, progress.value) * lineHeight;
      // The viewport reads its position after this.
      position.correctBy(
        top - (_anchorTop ?? places.top(anchor, 0) * lineHeight),
      );
      _anchorTop = top;
    }
    size = constraints.constrain(
      Size(constraints.maxWidth, places.total(progress.value) * lineHeight),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final _MovingRows(:movement, :progress, :lineHeight, :ground) = _widget;
    var child = firstChild;
    for (final i in _widget.built) {
      final row = child!;
      child = childAfter(row);
      final there = movement.lines[i].at(progress.value);
      final at = offset + (row.parentData! as _RowParentData).offset;
      if (there >= 1) {
        context.paintChild(row, at);
        continue;
      }
      if (there * lineHeight < 0.5) continue;
      final area = Offset.zero & Size(size.width, there * lineHeight);
      context
        ..pushClipRect(
          needsCompositing,
          at,
          area,
          (context, offset) => context.paintChild(row, offset),
        )
        // The same as fading the row, without a layer for each.
        ..canvas.drawRect(
          area.shift(at),
          Paint()..color = ground.withValues(alpha: 1 - there),
        );
    }
  }
}
