import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/graph_rows.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// How one History row shares its width: worked out once for the whole list,
/// from the widest graph, the panel and the window.
@immutable
final class GraphLayout {
  const GraphLayout({
    required this.graphWidth,
    this.hiddenFromLane,
    this.showAuthorName = true,
    this.showSha = true,
  });

  factory GraphLayout.fit({
    required GraphMetrics metrics,
    required int maxLane,
    required double panelWidth,
    required double windowWidth,
  }) {
    final full = metrics.lanePad + maxLane * metrics.laneGap + metrics.laneTail;
    // The message keeps most of the row, whatever the number of lines. The
    // first line without room still shows, faded, at the edge.
    final lanes = math.max(
      2,
      (panelWidth * _maxGraphShare - metrics.lanePad) ~/ metrics.laneGap,
    );
    final clipped =
        metrics.lanePad + lanes * metrics.laneGap + metrics.laneTail / 2;
    final fits = full <= clipped;
    return GraphLayout(
      graphWidth: fits ? full : clipped,
      hiddenFromLane: fits ? null : lanes,
      showAuthorName: windowWidth >= 1180 && panelWidth >= 640,
      showSha: windowWidth >= 1080 && panelWidth >= 520,
    );
  }

  static const _maxGraphShare = 0.36;

  /// From the left edge of the row to its signs and message.
  final double graphWidth;

  /// First lane that has no room, or null when every line fits.
  final int? hiddenFromLane;
  final bool showAuthorName;
  final bool showSha;

  @override
  bool operator ==(Object other) =>
      other is GraphLayout &&
      other.graphWidth == graphWidth &&
      other.hiddenFromLane == hiddenFromLane &&
      other.showAuthorName == showAuthorName &&
      other.showSha == showSha;

  @override
  int get hashCode =>
      Object.hash(graphWidth, hiddenFromLane, showAuthorName, showSha);
}

/// Where every point of the map is, in list coordinates: x from the left edge,
/// y from the top of the first row.
///
/// At rest a point sits on its row and lane. [moveTo] slides the stops in view
/// from where they are now to a new layout; called again halfway, it starts
/// from the current place. Notifies on every step.
class GraphPositions extends ChangeNotifier {
  GraphPositions({
    required TickerProvider vsync,
    required List<CommitNode> nodes,
    required GraphMetrics metrics,
    required this.rows,
  }) : _nodes = nodes,
       _metrics = metrics,
       _controller = AnimationController(vsync: vsync, value: 1) {
    _controller.addListener(notifyListeners);
  }

  final AnimationController _controller;
  List<CommitNode> _nodes;
  GraphMetrics _metrics;
  Curve _curve = Curves.linear;

  /// Where the rows are at this moment, kept level with the gaps by the map.
  GraphRows rows;

  /// How far each row in view started from its place.
  Map<int, Offset> _start = const {};

  /// Rows that come in for the first time, one row down from above.
  Set<int> _arriving = const {};
  final Map<(int, int), Offset> _between = {};

  bool get isMoving => _start.isNotEmpty && _controller.value < 1;

  Offset _rest(int row, int lane) => Offset(
    _metrics.lanePad + lane * _metrics.laneGap,
    rows.topOf(row) + rows.rowHeight / 2,
  );

  Offset at(int row, int lane) {
    final rest = _rest(row, lane);
    if (!isMoving) return rest;
    final left = 1 - _curve.transform(_controller.value);
    return rest + _startOf(row, lane) * left;
  }

  /// How far [row] still is from its place, for what is drawn beside its stop.
  double shiftOf(int row) {
    final start = _start[row];
    if (start == null || !isMoving) return 0;
    return start.dy * (1 - _curve.transform(_controller.value));
  }

  /// How much of [row] shows, while it comes in.
  double presenceOf(int row) => isMoving && _arriving.contains(row)
      ? _curve.transform(_controller.value)
      : 1;

  /// A line passing through a row moves with the two stops it joins.
  Offset _startOf(int row, int lane) {
    if (row < _nodes.length && _nodes[row].lane == lane) {
      return _start[row] ?? Offset.zero;
    }
    return _between.putIfAbsent((row, lane), () {
      final above = _stopOnLine(row, lane, -1);
      final below = _stopOnLine(row, lane, 1);
      return Offset.lerp(
        _start[above] ?? Offset.zero,
        _start[below] ?? Offset.zero,
        (row - above) / (below - above),
      )!;
    });
  }

  /// The nearest row above or below where the line in [lane] has a stop. Rows
  /// out of view are still, so the search ends at them.
  int _stopOnLine(int row, int lane, int step) {
    var r = row + step;
    while (_start.containsKey(r) &&
        _nodes[r].lane != lane &&
        !(step < 0 && _leavesInto(_nodes[r], lane))) {
      r += step;
    }
    return r;
  }

  static bool _leavesInto(CommitNode node, int lane) => node.bottomSegments.any(
    (s) => s.fromLane == node.lane && s.toLane == lane,
  );

  /// Switches to [nodes]. The commits in both windows of rows slide to their
  /// new place; any other commit is there at once. A commit of a preview comes
  /// from the one it is made from in [origins], and goes back there; one made
  /// from none, in [arriving], comes in from above.
  void moveTo(
    List<CommitNode> nodes, {
    required GraphMetrics metrics,
    required GraphRows rows,
    required (int, int) oldRows,
    required (int, int) newRows,
    required Duration duration,
    required Curve curve,
    Map<CommitSha, CommitSha> origins = const {},
    Set<CommitSha> arriving = const {},
  }) {
    if (identical(nodes, _nodes) && metrics == _metrics) {
      this.rows = rows;
      if (duration == Duration.zero && _controller.isAnimating) {
        _controller.value = 1;
      }
      return;
    }
    final before = {
      for (
        var r = oldRows.$1;
        r <= math.min(oldRows.$2, _nodes.length - 1);
        r++
      )
        _nodes[r].commit.sha: at(r, _nodes[r].lane),
    };
    _nodes = nodes;
    _metrics = metrics;
    this.rows = rows;
    _between.clear();
    _start = {};
    _arriving = {};
    for (var r = newRows.$1; r <= math.min(newRows.$2, nodes.length - 1); r++) {
      final sha = nodes[r].commit.sha;
      final from = before[sha] ?? before[origins[sha]];
      if (from != null) {
        _start[r] = from - _rest(r, nodes[r].lane);
      } else if (arriving.contains(sha)) {
        _start[r] = Offset(0, -rows.rowHeight);
        _arriving.add(r);
      } else {
        _start[r] = Offset.zero;
      }
    }
    _curve = curve;
    if (duration == Duration.zero ||
        _start.values.every((offset) => offset == Offset.zero)) {
      _start = const {};
      _controller.value = 1;
      return;
    }
    _controller.value = 0;
    unawaited(_controller.animateTo(1, duration: duration));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
