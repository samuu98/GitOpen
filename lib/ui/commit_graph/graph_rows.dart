import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Where each row of the list is, with the gaps open under some of them: the
/// one place that turns a row into an offset and back.
@immutable
final class GraphRows {
  const GraphRows({
    required this.rowHeight,
    this.inset = 0,
    this.gaps = const [],
  });

  final double rowHeight;

  /// Space the list leaves above its first row and below its last.
  final double inset;

  /// How much is open under a row, from the first row down.
  final List<({int row, double height})> gaps;

  /// From the top of the first row to the top of [row].
  double topOf(int row) {
    var top = row * rowHeight;
    for (final gap in gaps) {
      if (gap.row < row) top += gap.height;
    }
    return top;
  }

  /// From the start of the list to the top of [row].
  double offsetOf(int row) => inset + topOf(row);

  /// Height of the whole list when it has [count] rows.
  double extentOf(int count) => topOf(count) + inset * 2;

  /// How many rows are above [offset] in the list. It goes on past the last
  /// row, and stands still along a gap.
  double rowsAbove(double offset) {
    var y = offset - inset;
    for (final gap in gaps) {
      final top = (gap.row + 1) * rowHeight;
      if (y <= top) break;
      y = math.max(top, y - gap.height);
    }
    return y / rowHeight;
  }
}
