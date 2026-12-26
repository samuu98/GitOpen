import 'dart:math' as math;
import 'dart:typed_data';

/// Edits looked for between two versions of a stretch of lines before it is
/// split at the lines both have once: the work grows with the square of it.
const _maxEdits = 400;

/// For each line of [to], the line of [from] it was, or -1 when it is new.
/// The pairs never cross.
List<int> matchLines(List<String> from, List<String> to) {
  final ids = <String, int>{};
  Int32List number(List<String> lines) => Int32List.fromList([
    for (final line in lines) ids.putIfAbsent(line, () => ids.length),
  ]);
  final a = number(from);
  final b = number(to);
  final pairs = List.filled(b.length, -1);
  final open = [(0, a.length, 0, b.length)];
  while (open.isNotEmpty) {
    var (aFrom, aTo, bFrom, bTo) = open.removeLast();
    while (aFrom < aTo && bFrom < bTo && a[aFrom] == b[bFrom]) {
      pairs[bFrom++] = aFrom++;
    }
    while (aFrom < aTo && bFrom < bTo && a[aTo - 1] == b[bTo - 1]) {
      pairs[--bTo] = --aTo;
    }
    if (aFrom == aTo || bFrom == bTo) continue;
    if (_shortestEdit(a, aFrom, aTo, b, bFrom, bTo, pairs)) continue;
    final anchors = _anchors(a, aFrom, aTo, b, bFrom, bTo);
    if (anchors.isEmpty) continue;
    for (final (x, y) in anchors) {
      pairs[y] = x;
      open.add((aFrom, x, bFrom, y));
      aFrom = x + 1;
      bFrom = y + 1;
    }
    open.add((aFrom, aTo, bFrom, bTo));
  }
  return pairs;
}

/// Myers' greedy algorithm. False, with nothing paired, when the two stretches
/// are more than [_maxEdits] apart.
bool _shortestEdit(
  Int32List a,
  int aFrom,
  int aTo,
  Int32List b,
  int bFrom,
  int bTo,
  List<int> pairs,
) {
  final n = aTo - aFrom;
  final m = bTo - bFrom;
  final limit = math.min(n + m, _maxEdits);
  // Furthest x on each diagonal, from -d to d.
  final trace = <Int32List>[];
  var last = Int32List(1);
  for (var d = 0; d <= limit; d++) {
    final reached = Int32List(2 * d + 1);
    for (var k = -d; k <= d; k += 2) {
      int x;
      if (d == 0) {
        x = 0;
      } else {
        // [last] holds the diagonals from -(d - 1) to d - 1.
        final down = k + 1 <= d - 1 ? last[k + d] : -1;
        final right = k - 1 >= 1 - d ? last[k + d - 2] + 1 : -1;
        x = math.max(down, right);
      }
      var y = x - k;
      while (x < n && y < m && a[aFrom + x] == b[bFrom + y]) {
        x++;
        y++;
      }
      reached[k + d] = x;
      if (x >= n && y >= m) {
        trace.add(reached);
        _walkBack(trace, n, m, aFrom, bFrom, pairs);
        return true;
      }
    }
    trace.add(reached);
    last = reached;
  }
  return false;
}

void _walkBack(
  List<Int32List> trace,
  int n,
  int m,
  int aFrom,
  int bFrom,
  List<int> pairs,
) {
  var x = n;
  var y = m;
  for (var d = trace.length - 1; d > 0; d--) {
    final k = x - y;
    final before = trace[d - 1];
    final down = k + 1 <= d - 1 ? before[k + d] : -1;
    final right = k - 1 >= 1 - d ? before[k + d - 2] + 1 : -1;
    final start = math.max(down, right);
    while (x > start) {
      pairs[bFrom + --y] = aFrom + --x;
    }
    down >= right ? y-- : x--;
  }
  while (x > 0) {
    pairs[bFrom + --y] = aFrom + --x;
  }
}

/// The lines each stretch has exactly once, in the longest run that keeps the
/// order of both.
List<(int, int)> _anchors(
  Int32List a,
  int aFrom,
  int aTo,
  Int32List b,
  int bFrom,
  int bTo,
) {
  Map<int, int> once(Int32List lines, int from, int to) {
    final at = <int, int>{};
    for (var i = from; i < to; i++) {
      at[lines[i]] = at.containsKey(lines[i]) ? -1 : i;
    }
    return at..removeWhere((_, i) => i < 0);
  }

  final inB = once(b, bFrom, bTo);
  final common = [
    for (final MapEntry(key: id, value: x) in once(a, aFrom, aTo).entries)
      if (inB[id] case final y?) (x, y),
  ]..sort((p, q) => p.$1.compareTo(q.$1));
  // The end of the best run of each length, and what came before each pair.
  final ends = <int>[];
  final before = List.filled(common.length, -1);
  for (var i = 0; i < common.length; i++) {
    var low = 0;
    var high = ends.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      common[ends[middle]].$2 < common[i].$2 ? low = middle + 1 : high = middle;
    }
    if (low > 0) before[i] = ends[low - 1];
    low == ends.length ? ends.add(i) : ends[low] = i;
  }
  final run = <(int, int)>[];
  for (var i = ends.isEmpty ? -1 : ends.last; i >= 0; i = before[i]) {
    run.add(common[i]);
  }
  return run.reversed.toList();
}

/// A line on its way: how much of it is there at the start of a movement and
/// at its end, 0 for none and 1 for all.
final class MovingLine<T> {
  const MovingLine(this.id, this.line, {required this.from, required this.to});

  /// The same for as long as the line is on show.
  final int id;
  final T line;
  final double from;
  final double to;

  double at(double progress) => from + (to - from) * progress;
}

/// Lines with less than this left are gone.
const _gone = 0.02;

/// Turns the lines on show, stopped at [progress] of their movement, towards
/// [target]. Each one goes on from where it is: what was leaving and is in
/// [target] comes back. The ids of new lines come from [nextId].
List<MovingLine<T>> turnTowards<T>(
  List<MovingLine<T>> shown,
  double progress,
  List<T> target, {
  required String Function(T line) textOf,
  required int Function() nextId,
}) {
  final here = [
    for (final line in shown)
      if (line.to > 0 || line.at(progress) > _gone) line,
  ];
  final pairs = matchLines(
    [for (final line in here) textOf(line.line)],
    [for (final line in target) textOf(line)],
  );
  final result = <MovingLine<T>>[];
  var next = 0;
  void leave(int until) {
    for (; next < until; next++) {
      final line = here[next];
      result.add(
        MovingLine(line.id, line.line, from: line.at(progress), to: 0),
      );
    }
  }

  for (final (i, line) in target.indexed) {
    final was = pairs[i];
    if (was < 0) {
      result.add(MovingLine(nextId(), line, from: 0, to: 1));
      continue;
    }
    leave(was);
    result.add(
      MovingLine(here[was].id, line, from: here[was].at(progress), to: 1),
    );
    next = was + 1;
  }
  leave(here.length);
  return result;
}
