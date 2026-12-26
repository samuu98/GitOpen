import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/conflict_in_line.dart';
import 'package:gitopen/ui/commit_graph/future_graph.dart';
import 'package:gitopen/ui/commit_graph/graph_gaps.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/commit_graph/graph_lines_painter.dart';
import 'package:gitopen/ui/commit_graph/graph_rows.dart';
import 'package:gitopen/ui/commit_graph/sliver_gap.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The scrolling list of commits with the metro map drawn over it. When the
/// commits change place, rows, stops and lines slide there together. One row
/// can have something open under it, and the lines stretch through that gap; so
/// they do through the conflict open under the commit being prepared.
class GraphMap extends StatefulWidget {
  const GraphMap({
    required this.controller,
    required this.nodes,
    required this.maxLane,
    required this.headSha,
    required this.hasMore,
    required this.rowBuilder,
    super.key,
    this.returns = false,
    this.revealOpen = true,
    this.openIndex,
    this.openHeight = 0,
    this.openBuilder,
    this.keepRowStill = false,
    this.requestRow,
    this.restoring = false,
    this.branch,
    this.ghosts,
    this.origins = const {},
    this.conflict,
    this.onGhostsGone,
  });

  final ScrollController controller;
  final List<CommitNode> nodes;
  final int maxLane;
  final CommitSha? headSha;

  /// Adds a loading row at the end while older commits remain.
  final bool hasMore;
  final Widget Function(BuildContext context, int index, GraphLayout layout)
  rowBuilder;

  /// The list was on screen before, and starts from where it was left.
  final bool returns;
  final bool revealOpen;

  /// The row with something open under it.
  final int? openIndex;

  /// How much opens, at most what fits in the window under its row.
  final double openHeight;

  /// What is open, to the right of the map.
  final WidgetBuilder? openBuilder;

  /// The last change of [openIndex] came from the pointer: that row stays
  /// under it.
  final bool keepRowStill;

  /// An external reveal, including the first result of a search.
  final int? requestRow;
  final String? branch;
  final bool restoring;

  /// The commits among [nodes] that are a preview, or were one until now.
  final GraphGhosts? ghosts;

  /// The commit each commit of a preview is made from, in both directions.
  final Map<CommitSha, CommitSha> origins;

  /// The conflict open under the first row, which is [stopSha].
  final Widget? conflict;

  /// Called when the [ghosts] that leave have faded.
  final VoidCallback? onGhostsGone;

  @override
  State<GraphMap> createState() => GraphMapState();
}

class GraphMapState extends State<GraphMap> with TickerProviderStateMixin {
  static const _start = ValueKey('start');

  late final GraphGaps _gaps = GraphGaps(
    vsync: this,
    scroll: widget.controller,
    rows: const GraphRows(rowHeight: 1),
    onSettled: () => setState(() {}),
  );
  late final AnimationController _landing = AnimationController(
    vsync: this,
    value: 1,
  );
  GraphPositions? _positions;
  late GraphMetrics _metrics;
  double _height = 0;

  /// What was open last under each gap, shown until the gap has closed.
  final Map<CommitSha, Widget> _contents = {};

  int get _count => widget.nodes.length + (widget.hasMore ? 1 : 0);

  @override
  void initState() {
    super.initState();
    _gaps.addListener(() => _positions?.rows = _gaps.rows);
    // The conflict comes first.
    if (widget.revealOpen &&
        widget.openIndex != null &&
        widget.conflict == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.openIndex == null) return;
        show(widget.openIndex!, near: widget.returns, instant: true);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
    if (_landing.isAnimating && AppMotion.of(context).fast == Duration.zero) {
      _landing.value = 1;
      if (widget.ghosts?.leaving ?? false) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _finishLeaving());
      }
    }
  }

  void _finishLeaving() {
    if (mounted && (widget.ghosts?.leaving ?? false) && _landing.isCompleted) {
      widget.onGhostsGone?.call();
    }
  }

  @override
  void didUpdateWidget(GraphMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.openIndex;
    final next = widget.openIndex;
    final navigating =
        oldWidget.ghosts != null && widget.ghosts == null ||
        widget.restoring ||
        widget.requestRow != null ||
        previous != null &&
            next != null &&
            oldWidget.nodes[previous].commit.sha !=
                widget.nodes[next].commit.sha ||
        oldWidget.branch != widget.branch &&
            widget.ghosts == null &&
            oldWidget.ghosts == null;
    _follow(navigating: navigating);
    if (_landing.isAnimating &&
        !(widget.ghosts?.leaving ?? false) &&
        !(widget.ghosts?.landed ?? false)) {
      _landing.value = 1;
    }
    final motion = AppMotion.of(context);
    if ((widget.ghosts?.leaving ?? false) &&
        !(oldWidget.ghosts?.leaving ?? false)) {
      _landing.value = motion.fast == Duration.zero ? 1 : 0;
      unawaited(
        _landing
            .animateTo(1, duration: motion.fast, curve: motion.curve)
            .then((_) => _finishLeaving()),
      );
    }
    if ((widget.ghosts?.landed ?? false) &&
        !(oldWidget.ghosts?.landed ?? false)) {
      _landing.value = motion.rearrange == Duration.zero ? 1 : 0;
      unawaited(
        _landing.animateTo(
          1,
          duration: motion.rearrange,
          curve: motion.closeDashes,
        ),
      );
    }
  }

  /// Moves the map to the current commits, density, window and open row.
  void _follow({bool navigating = false}) {
    final motion = AppMotion.of(context);
    final spacing = AppSpacing.of(context);
    final metrics = spacing.graph;
    final positions = _positions;
    final oldRows = _rowsInView();
    final before = _gaps.rows;
    _gaps.follow(
      nodes: widget.nodes,
      count: _count,
      rowHeight: metrics.rowHeight,
      inset: spacing.sm,
      viewport: _height,
      open: [
        if (widget.conflict != null)
          (row: 0, height: ConflictInLine.heightIn(context, _height)),
        if (widget.openIndex case final row?)
          (
            row: row,
            height: math.min(
              widget.openHeight,
              _height == 0
                  ? double.infinity
                  : math.max(0, _height - metrics.rowHeight),
            ),
          ),
      ],
      still: widget.keepRowStill && widget.requestRow == null,
      duration: navigating ? Duration.zero : motion.normal,
      curve: motion.curve,
    );
    placeRequest();
    if (positions == null) {
      _positions = GraphPositions(
        vsync: this,
        nodes: widget.nodes,
        metrics: metrics,
        rows: _gaps.rows,
      );
    } else {
      positions
        ..rows = before
        ..moveTo(
          widget.nodes,
          metrics: metrics,
          rows: _gaps.rows,
          oldRows: oldRows,
          newRows: _rowsInView(),
          duration: navigating ? Duration.zero : motion.rearrange,
          curve: motion.rearrangeCurve,
          origins: widget.origins,
          arriving: widget.ghosts?.landed ?? false
              ? const {}
              : widget.ghosts?.commits ?? const {},
        );
    }
    _metrics = metrics;
  }

  double get _offset =>
      widget.controller.hasClients ? widget.controller.offset : 0;

  (int, int) _rowsInView() {
    final rows = _gaps.rows;
    return (
      math.max(0, rows.rowsAbove(_offset).floor() - 1),
      rows.rowsAbove(_offset + _height).ceil(),
    );
  }

  /// Where the rows are now.
  GraphRows get rows => _gaps.rows;

  /// The first row that is whole in the window.
  int get firstRow => math.max(0, rows.rowsAbove(_offset).ceil());

  /// Rows that fit in the window.
  int get rowsPerPage => _height ~/ _metrics.rowHeight;

  /// The place of [row] on the screen.
  Rect placeOf(int row) {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset(0, rows.offsetOf(row) - _offset)) &
        Size(box.size.width, _metrics.rowHeight);
  }

  /// Align a request before the first layout, also on a newly attached list.
  void placeRequest() {
    final row = widget.requestRow;
    if (row == null || !widget.controller.hasClients || _height == 0) return;
    widget.controller.position.correctPixels(_target(row, near: row == 0));
  }

  double _target(int row, {required bool near}) {
    final end = math.max<double>(0, rows.extentOf(_count) - _height);
    final top = rows.offsetOf(row);
    final block = _gaps.all
        .where((gap) => gap.row == row)
        .fold(rows.rowHeight, (sum, gap) => sum + gap.height);
    final double target;
    if (near) {
      if (top >= _offset && top + block <= _offset + _height) return _offset;
      target = top < _offset ? top - rows.inset : top + block - _height;
    } else {
      target = math.min(top, top - (_height - block) / 2);
    }
    return target.clamp(0.0, end);
  }

  /// Scrolls [row] to the middle of the window, or just into view when it is
  /// [near] and the list should move as little as possible.
  void show(int row, {bool near = false, bool instant = false}) {
    if (!widget.controller.hasClients) return;
    final motion = AppMotion.of(context);
    final offset = _target(row, near: near);
    if (offset == _offset) return;
    if (instant || motion.normal == Duration.zero) {
      widget.controller.jumpTo(offset);
      return;
    }
    unawaited(
      widget.controller.animateTo(
        offset,
        duration: motion.normal,
        curve: motion.curve,
      ),
    );
  }

  @override
  void dispose() {
    _gaps.dispose();
    _positions?.dispose();
    _landing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final positions = _positions!;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight != _height) {
          _height = constraints.maxHeight;
          _follow();
        }
        final layout = GraphLayout.fit(
          metrics: _metrics,
          maxLane: widget.maxLane,
          panelWidth: constraints.maxWidth,
          windowWidth: MediaQuery.sizeOf(context).width,
        );
        return Stack(
          children: [
            CustomScrollView(
              controller: widget.controller,
              center: _start,
              slivers: _slivers(context, layout),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: GraphLinesPainter(
                      nodes: widget.nodes,
                      positions: positions,
                      scroll: widget.controller,
                      metrics: _metrics,
                      layout: layout,
                      lineColors: palette.lanePalette,
                      stopFill: palette.bg1,
                      headSha: widget.headSha,
                      hasMore: widget.hasMore,
                      gaps: _gaps,
                      ghosts: widget.ghosts,
                      landing: _landing,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Rows, the gap, rows: one more of each while another gap closes.
  List<Widget> _slivers(BuildContext context, GraphLayout layout) {
    _contents.removeWhere(
      (sha, _) => !_gaps.all.any(
        (gap) => gap.sha == sha && (gap.isOpen || gap.height > 0),
      ),
    );
    final inset = SliverToBoxAdapter(
      key: _start,
      child: SizedBox(height: _gaps.rows.inset),
    );
    final slivers = <Widget>[
      SliverGap(changes: _gaps, extent: () => _gaps.lead),
      inset,
    ];
    var first = 0;
    for (final gap in _gaps.all) {
      if (gap.row >= first) slivers.add(_rows(first, gap.row + 1, layout));
      first = gap.row + 1;
      if (gap.isOpen) {
        final isConflict = gap.sha == stopSha;
        _contents[gap.sha] = Padding(
          padding: EdgeInsets.only(
            left: isConflict
                ? ConflictInLine.leftIn(context, layout)
                : layout.graphWidth,
          ),
          child: isConflict
              ? widget.conflict
              : Builder(builder: widget.openBuilder!),
        );
      }
      slivers.add(
        SliverGap(
          key: ValueKey(gap.sha),
          changes: Listenable.merge([_gaps, _positions]),
          extent: () => gap.height,
          childHeight: gap.full,
          shift: () => _positions!.shiftOf(gap.row),
          child: IgnorePointer(
            ignoring: !gap.isOpen,
            child: ExcludeFocus(
              excluding: !gap.isOpen,
              child: _contents[gap.sha] ?? const SizedBox.shrink(),
            ),
          ),
        ),
      );
    }
    if (first < _count) slivers.add(_rows(first, _count, layout));
    return slivers..add(
      SliverGap(
        changes: _gaps,
        extent: () => _gaps.tail + _gaps.rows.inset,
      ),
    );
  }

  /// The place of the row with [key] among those from [first], so that it
  /// moves there as it is. A row that went far away is built again.
  int? _indexOf(Key key, int first, int end) {
    final (top, bottom) = _rowsInView();
    final last = math.min(math.min(end, widget.nodes.length), bottom + 40);
    for (var i = math.max(first, top - 40); i < last; i++) {
      if (key == ValueKey(widget.nodes[i].commit.sha)) return i - first;
    }
    return null;
  }

  Widget _rows(int first, int end, GraphLayout layout) {
    final positions = _positions!;
    // The rows are one stop of the Tab key, which passes over what is in them.
    return Focus(
      key: ValueKey(first),
      canRequestFocus: false,
      skipTraversal: true,
      descendantsAreTraversable: false,
      includeSemantics: false,
      child: _RowList(
        itemExtent: _metrics.rowHeight,
        delegate: SliverChildBuilderDelegate(
          childCount: end - first,
          findChildIndexCallback: (key) => _indexOf(key, first, end),
          (
            context,
            index,
          ) {
            final i = first + index;
            if (i >= widget.nodes.length) {
              return const Center(
                child: SizedBox(
                  height: 14,
                  width: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
              );
            }
            final sha = widget.nodes[i].commit.sha;
            final leaves =
                (widget.ghosts?.leaving ?? false) &&
                widget.ghosts!.commits.contains(sha);
            return AnimatedBuilder(
              key: ValueKey(sha),
              animation: leaves ? _landing : positions,
              builder: (context, row) => Transform.translate(
                offset: Offset(0, positions.shiftOf(i)),
                child: Opacity(
                  opacity: leaves
                      ? 1 - _landing.value
                      : positions.presenceOf(i),
                  child: row,
                ),
              ),
              child: widget.rowBuilder(context, i, layout),
            );
          },
        ),
      ),
    );
  }
}

/// Rows that measure themselves again when they change. Flutter's own list
/// does it only once it scrolls, and one that has grown out of view would stop
/// a scroll at its old end.
class _RowList extends SliverFixedExtentList {
  const _RowList({required super.delegate, required super.itemExtent});

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSliverFixedExtentList renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.markNeedsLayout();
  }
}
