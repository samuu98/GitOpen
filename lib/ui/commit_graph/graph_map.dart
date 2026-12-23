import 'package:flutter/material.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/commit_graph/graph_lines_painter.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The scrolling list of commits with the metro map drawn over it. When the
/// commits change place, rows, stops and lines slide there together.
class GraphMap extends StatefulWidget {
  const GraphMap({
    required this.controller,
    required this.nodes,
    required this.maxLane,
    required this.headSha,
    required this.hasMore,
    required this.rowBuilder,
    super.key,
  });

  final ScrollController controller;
  final List<CommitNode> nodes;
  final int maxLane;
  final CommitSha? headSha;

  /// Adds a loading row at the end while older commits remain.
  final bool hasMore;
  final Widget Function(BuildContext context, int index, GraphLayout layout)
  rowBuilder;

  @override
  State<GraphMap> createState() => _GraphMapState();
}

class _GraphMapState extends State<GraphMap>
    with SingleTickerProviderStateMixin {
  GraphPositions? _positions;
  late GraphMetrics _metrics;
  double _height = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(GraphMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    _follow();
  }

  /// Moves the map to the current commits and density.
  void _follow() {
    final motion = AppMotion.of(context);
    final metrics = AppSpacing.of(context).graph;
    final positions = _positions;
    if (positions == null) {
      _positions = GraphPositions(
        vsync: this,
        nodes: widget.nodes,
        metrics: metrics,
      );
    } else {
      positions.moveTo(
        widget.nodes,
        metrics: metrics,
        oldRows: _rowsInView(_metrics),
        newRows: _rowsInView(metrics),
        duration: motion.rearrange,
        curve: motion.rearrangeCurve,
      );
    }
    _metrics = metrics;
  }

  (int, int) _rowsInView(GraphMetrics metrics) {
    final offset = widget.controller.hasClients ? widget.controller.offset : 0;
    final first = offset ~/ metrics.rowHeight;
    return (
      first > 0 ? first - 1 : 0,
      first + (_height / metrics.rowHeight).ceil() + 1,
    );
  }

  @override
  void dispose() {
    _positions?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final topInset = AppSpacing.of(context).sm;
    final positions = _positions!;
    return LayoutBuilder(
      builder: (context, constraints) {
        _height = constraints.maxHeight;
        final layout = GraphLayout.fit(
          metrics: _metrics,
          maxLane: widget.maxLane,
          panelWidth: constraints.maxWidth,
          windowWidth: MediaQuery.sizeOf(context).width,
        );
        return Stack(
          children: [
            ListView.builder(
              controller: widget.controller,
              padding: EdgeInsets.symmetric(vertical: topInset),
              itemExtent: _metrics.rowHeight,
              itemCount: widget.nodes.length + (widget.hasMore ? 1 : 0),
              itemBuilder: (context, i) {
                if (i >= widget.nodes.length) {
                  return const Center(
                    child: SizedBox(
                      height: 14,
                      width: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.5),
                    ),
                  );
                }
                return AnimatedBuilder(
                  animation: positions,
                  builder: (context, row) => Transform.translate(
                    offset: Offset(0, positions.shiftOf(i)),
                    child: row,
                  ),
                  child: widget.rowBuilder(context, i, layout),
                );
              },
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
                      topInset: topInset,
                      lineColors: palette.lanePalette,
                      stopFill: palette.bg1,
                      headSha: widget.headSha,
                      hasMore: widget.hasMore,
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
}
