import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/graph_rows.dart';

/// Room under the row of a commit, open or closing.
class GraphGap {
  GraphGap(this.sha, this.row);

  final CommitSha sha;
  int row;
  bool isOpen = true;

  /// How much of [full] shows now.
  double height = 0;

  /// The height of what is in it, which does not change while it opens.
  double full = 0;
  double _from = 0;

  double get _to => isOpen ? full : 0;
}

/// Opens and closes the gaps of the list, and scrolls it meanwhile so that the
/// row the user acted on keeps its place. A change halfway starts from the
/// heights of that moment. Notifies on every step.
class GraphGaps extends ChangeNotifier {
  GraphGaps({
    required TickerProvider vsync,
    required this.scroll,
    required GraphRows rows,
    required this.onSettled,
  }) : _rows = rows,
       _controller = AnimationController(vsync: vsync, value: 1) {
    _controller.addListener(_step);
    scroll.addListener(_onScroll);
  }

  final ScrollController scroll;

  /// Called when the last movement ends, and what closed can go away.
  final VoidCallback onSettled;
  final AnimationController _controller;
  Curve _curve = Curves.linear;

  GraphRows _rows;
  GraphRows get rows => _rows;

  /// From the first row down.
  List<GraphGap> get all => _all;
  List<GraphGap> _all = const [];

  List<CommitNode> _nodes = const [];
  int _count = 0;
  double _viewport = 0;

  /// Room above the first row and below the last, there only as long as a row
  /// near the ends of the list needs it to stay where it was clicked.
  double lead = 0;
  double tail = 0;

  /// The row that decides the scroll offset while the gaps move, and where its
  /// top goes in the viewport.
  GraphGap? _anchor;
  int _anchorRow = 0;
  double _fromY = 0;
  double _toY = 0;
  bool _still = false;

  /// The offset set last: a difference is the user scrolling meanwhile.
  double _offset = 0;

  GraphRows _rowsWith(double Function(GraphGap gap) height) => GraphRows(
    rowHeight: _rows.rowHeight,
    inset: _rows.inset,
    gaps: [for (final gap in _all) (row: gap.row, height: height(gap))],
  );

  double _endOf(GraphRows rows) =>
      math.max(0, rows.extentOf(_count) - _viewport);

  /// Room the list needs below its last row to stay at [offset].
  double _tailAt(double offset) => offset <= 0
      ? 0
      : math.max(0, offset + _viewport - _rows.extentOf(_count));

  /// Brings the gaps to the current commits, density and window, and opens the
  /// ones of [open] while the others close.
  ///
  /// With [still] the row stays exactly where it is, unless what opens would
  /// not fit under it. Otherwise it takes the place of the row open before.
  void follow({
    required List<CommitNode> nodes,
    required int count,
    required double rowHeight,
    required double inset,
    required double viewport,
    required List<({int row, double height})> open,
    required bool still,
    required Duration duration,
    required Curve curve,
  }) {
    final changed = !identical(nodes, _nodes);
    if (changed) _find(nodes);
    _nodes = nodes;
    _count = count;
    _viewport = viewport;
    _rows = GraphRows(rowHeight: rowHeight, inset: inset);
    final wanted = {for (final gap in open) nodes[gap.row].commit.sha: gap};
    final closing = [
      for (final gap in _all)
        if (gap.isOpen && !wanted.containsKey(gap.sha)) gap,
    ];
    final opening = [
      for (final sha in wanted.keys)
        if (!_all.any((gap) => gap.isOpen && gap.sha == sha)) sha,
    ];
    if (closing.isEmpty && opening.isEmpty) {
      for (final gap in _all) {
        final height = wanted[gap.sha]?.height;
        if (height == null || height == gap.full) continue;
        gap.full = height;
        if (!_controller.isAnimating) gap.height = height;
      }
      if (duration == Duration.zero && _controller.isAnimating) {
        _controller.value = 1;
      }
      _rows = _rowsWith((gap) => gap.height);
      if (!_controller.isAnimating) {
        _trim();
      } else if (changed && scroll.hasClients) {
        // The row it goes by can be gone, and the list shorter than where it
        // is: without room the list would jump, as if the user scrolled.
        _anchorRow = math.min(_anchorRow, count - 1);
        _stayInside();
        tail = math.max(tail, _tailAt(scroll.offset));
      }
      notifyListeners();
      return;
    }

    _rows = _rowsWith((gap) => gap.height);
    for (final gap in closing) {
      gap.isOpen = false;
    }
    final gaps = {for (final gap in _all) gap.sha: gap};
    for (final MapEntry(key: sha, value: (:row, :height)) in wanted.entries) {
      (gaps[sha] ??= GraphGap(sha, row))
        ..isOpen = true
        ..full = height;
    }
    final before = closing.firstOrNull;
    final opened = gaps[opening.firstOrNull];
    _all = [
      for (final gap in gaps.values)
        if (gap.isOpen || gap.height > 0) gap,
    ]..sort((a, b) => a.row.compareTo(b.row));
    for (final gap in _all) {
      gap._from = gap.height;
    }
    if (scroll.hasClients) _aim(opened, before, still: still);
    _curve = curve;
    if (duration == Duration.zero || !scroll.hasClients) {
      _controller.value = 1;
      return;
    }
    _controller.value = 0;
    unawaited(
      _controller.animateTo(1, duration: duration).then((_) {
        if (_all.any((gap) => !gap.isOpen)) onSettled();
      }),
    );
  }

  /// Finds the gaps again in other commits. One whose commit is gone closes
  /// where it was.
  void _find(List<CommitNode> nodes) {
    for (final gap in _all) {
      if (gap.row < nodes.length && nodes[gap.row].commit.sha == gap.sha) {
        continue;
      }
      final row = nodes.indexWhere((node) => node.commit.sha == gap.sha);
      gap.row = row < 0 ? math.min(gap.row, nodes.length - 1) : row;
    }
    _all = [..._all]..sort((a, b) => a.row.compareTo(b.row));
  }

  void _aim(GraphGap? opened, GraphGap? before, {required bool still}) {
    _offset = scroll.offset;
    _still = still;
    double yOf(int row) => _rows.offsetOf(row) - _offset;

    _anchor = opened ?? before;
    if (opened == null &&
        yOf(before!.row) + _rows.rowHeight + before.height <= 0) {
      // All of it is above the window: what is in view stays.
      _anchor = null;
      _anchorRow = _rows.rowsAbove(_offset).ceil();
    }
    final row = _anchor?.row ?? _anchorRow;
    _fromY = yOf(row);
    _toY = _fromY;
    if (opened != null) {
      final block = _rows.rowHeight + opened.full;
      bool inView(double y) => y >= 0 && y + _rows.rowHeight <= _viewport;
      if (!still) {
        final previous = before == null ? null : yOf(before.row);
        if (previous != null && inView(previous)) {
          _toY = previous;
        } else if (!inView(_fromY)) {
          _toY = (_viewport - block) / 2;
        }
      }
      _toY = math.max(0, math.min(_toY, _viewport - block));
    }
    _stayInside();
  }

  /// Ends where the list does, unless a row is held where it was clicked.
  void _stayInside() {
    if (_still) return;
    final end = _rowsWith((gap) => gap._to);
    final top = end.offsetOf(_anchor?.row ?? _anchorRow);
    final offset = (top - _toY).clamp(0, _endOf(end));
    // The margin above the first row is not worth cutting.
    _toY = top - (offset < end.inset ? 0 : offset);
  }

  void _step() {
    final t = _curve.transform(_controller.value);
    for (final gap in _all) {
      gap.height = lerpDouble(gap._from, gap._to, t)!;
    }
    _rows = _rowsWith((gap) => gap.height);
    if (scroll.hasClients) {
      final scrolled = scroll.offset - _offset;
      _fromY -= scrolled;
      _toY -= scrolled;
      _offset =
          _rows.offsetOf(_anchor?.row ?? _anchorRow) -
          lerpDouble(_fromY, _toY, t)!;
      lead = math.max(0, -_offset);
      tail = _tailAt(_offset);
      // The gaps lay the list out again in this frame, with this offset.
      scroll.position.correctPixels(_offset);
    }
    notifyListeners();
  }

  /// Gives back the room at the ends as the user scrolls away from it.
  void _onScroll() {
    if (_controller.isAnimating ||
        SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
      return;
    }
    if (_trim()) notifyListeners();
  }

  bool _trim() {
    if (lead == 0 && tail == 0 || !scroll.hasClients) return false;
    final before = lead + tail;
    lead = math.min(lead, math.max(0, -scroll.offset));
    tail = math.min(tail, _tailAt(scroll.offset));
    return lead + tail < before;
  }

  @override
  void dispose() {
    scroll.removeListener(_onScroll);
    _controller.dispose();
    super.dispose();
  }
}
