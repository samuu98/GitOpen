import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Draws the metro map over the visible rows of History: lines first, then a
/// stop per commit. One painter serves the whole viewport and repaints on
/// scroll, so its cost follows the rows on screen and not the history.
class GraphLinesPainter extends CustomPainter {
  GraphLinesPainter({
    required this.nodes,
    required this.positions,
    required this.scroll,
    required this.metrics,
    required this.layout,
    required this.topInset,
    required this.lineColors,
    required this.stopFill,
    required this.headSha,
    required this.hasMore,
  }) : super(repaint: Listenable.merge([scroll, positions]));

  final List<CommitNode> nodes;
  final GraphPositions positions;
  final ScrollController scroll;
  final GraphMetrics metrics;
  final GraphLayout layout;

  /// Space the list leaves above its first row.
  final double topInset;
  final List<Color> lineColors;
  final Color stopFill;
  final CommitSha? headSha;

  /// Whether older commits exist: the last row's lines then go on below it.
  final bool hasMore;

  Color _color(int index) => lineColors[index % lineColors.length];

  @override
  void paint(Canvas canvas, Size size) {
    if (nodes.isEmpty) return;
    final offset = scroll.hasClients ? scroll.offset : 0.0;
    final height = metrics.rowHeight;
    final first = math.max(0, ((offset - topInset) / height).floor() - 1);
    final last = math.min(
      nodes.length - 1,
      ((offset - topInset + size.height) / height).ceil(),
    );
    final hidden = layout.hiddenFromLane;
    final area = Rect.fromLTWH(0, 0, layout.graphWidth, size.height);

    canvas
      ..save()
      ..clipRect(area);
    if (hidden != null) canvas.saveLayer(area, Paint());
    canvas
      ..save()
      ..translate(0, topInset - offset);
    _paintLines(canvas, first, last);
    for (var row = first; row <= last; row++) {
      if (hidden == null || nodes[row].lane < hidden) _paintStop(canvas, row);
    }
    canvas.restore();
    if (hidden != null) {
      _fadeLastLane(canvas, hidden, size.height);
      canvas
        ..restore()
        ..translate(0, topInset - offset);
      for (var row = first; row <= last; row++) {
        if (nodes[row].lane >= hidden) _paintHiddenStop(canvas, row, hidden);
      }
    }
    canvas.restore();
  }

  /// A line that goes straight on through several rows is one path, so no
  /// seam shows where rows meet.
  void _paintLines(Canvas canvas, int first, int last) {
    final hidden = layout.hiddenFromLane;
    final lines = <_Line>[];
    var open = <int, _Line>{};
    for (var row = first; row <= last; row++) {
      if (row == nodes.length - 1 && !hasMore) break;
      final node = nodes[row];
      final segments = node.bottomSegments;
      final firstParent = segments.length - node.commit.parentShas.length;
      final next = <int, _Line>{};
      for (final (i, segment) in segments.indexed) {
        final from = segment.fromLane;
        final to = segment.toLane;
        if (hidden != null && math.min(from, to) > hidden) continue;
        final a = positions.at(row, from);
        final b = positions.at(row + 1, to);
        final running = open[from];
        final _Line line;
        if (from == to && running != null && running.color == segment.color) {
          line = running;
        } else {
          line = _Line(segment.color)..path.moveTo(a.dx, a.dy);
          lines.add(line);
        }
        if (from == to) {
          line.path.lineTo(b.dx, b.dy);
          next[to] = line;
        } else if (i > firstParent) {
          _leave(line.path, a, b);
          next.putIfAbsent(to, () => line);
        } else {
          _join(line.path, a, b);
        }
      }
      open = next;
    }
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = metrics.lineWidth;
    for (final line in lines.reversed) {
      canvas.drawPath(line.path, paint..color = _color(line.color));
    }
  }

  // Shape of a turn, in rows: it takes 36 of the 42 px between two stops.
  static const _turn = 36 / 42;
  static const _farPull = 26 / 42;
  static const _nearPull = 8 / 42;

  /// A merged branch leaves the merge: it turns at once, then runs down.
  void _leave(Path path, Offset a, Offset b) {
    final h = metrics.rowHeight;
    path
      ..cubicTo(
        a.dx,
        a.dy + h * _farPull,
        b.dx,
        a.dy + h * _nearPull,
        b.dx,
        a.dy + h * _turn,
      )
      ..lineTo(b.dx, b.dy);
  }

  /// A branch joins the line it started from: it runs down, then turns in.
  void _join(Path path, Offset a, Offset b) {
    final h = metrics.rowHeight;
    path
      ..lineTo(a.dx, b.dy - h * _turn)
      ..cubicTo(
        a.dx,
        b.dy - h * _nearPull,
        b.dx,
        b.dy - h * _farPull,
        b.dx,
        b.dy,
      );
  }

  void _paintStop(Canvas canvas, int row) {
    final node = nodes[row];
    final center = positions.at(row, node.lane);
    final isHead = node.commit.sha == headSha;
    final radius = isHead ? metrics.headRadius : metrics.stopRadius;
    final stroke = isHead ? metrics.headStroke : metrics.stopStroke;
    canvas
      ..drawCircle(
        center,
        radius + stroke / 2,
        Paint()..color = _color(node.color),
      )
      ..drawCircle(center, radius - stroke / 2, Paint()..color = stopFill);
  }

  double _laneX(int lane) => metrics.lanePad + lane * metrics.laneGap;

  /// Lines without room fade out at the right edge instead of being cut.
  void _fadeLastLane(Canvas canvas, int hidden, double height) {
    final fade = Rect.fromLTRB(
      _laneX(hidden - 1) + metrics.headRadius + metrics.headStroke,
      0,
      layout.graphWidth,
      height,
    );
    canvas.drawRect(
      fade,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = const LinearGradient(
          colors: [Color(0xFF000000), Color(0x33000000)],
        ).createShader(fade),
    );
  }

  /// A commit whose line has no room: an arrow in the line's colour says that
  /// its stop is further right.
  void _paintHiddenStop(Canvas canvas, int row, int hidden) {
    final node = nodes[row];
    final reach = metrics.stopRadius * 0.7;
    final center = Offset(_laneX(hidden), positions.at(row, node.lane).dy);
    canvas.drawPath(
      Path()
        ..moveTo(center.dx - reach / 2, center.dy - reach)
        ..lineTo(center.dx + reach / 2, center.dy)
        ..lineTo(center.dx - reach / 2, center.dy + reach),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = metrics.stopStroke
        ..color = _color(node.color),
    );
  }

  @override
  bool shouldRepaint(GraphLinesPainter old) =>
      !identical(old.nodes, nodes) ||
      old.positions != positions ||
      old.scroll != scroll ||
      old.metrics != metrics ||
      old.layout != layout ||
      old.topInset != topInset ||
      old.lineColors != lineColors ||
      old.stopFill != stopFill ||
      old.headSha != headSha ||
      old.hasMore != hasMore;
}

class _Line {
  _Line(this.color);
  final int color;
  final Path path = Path();
}
