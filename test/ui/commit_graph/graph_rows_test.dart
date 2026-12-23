import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/commit_graph/graph_rows.dart';

void main() {
  test('rows and offsets turn into each other', () {
    const rows = GraphRows(rowHeight: 40, inset: 8);
    expect(rows.topOf(3), 120);
    expect(rows.offsetOf(3), 128);
    expect(rows.rowsAbove(128), 3);
    expect(rows.rowsAbove(148), 3.5);
    expect(rows.extentOf(10), 416);
  });

  test('a gap moves the rows below it and none above', () {
    const rows = GraphRows(
      rowHeight: 40,
      inset: 8,
      gaps: [(row: 1, height: 100), (row: 4, height: 30)],
    );
    expect(
      [for (var i = 0; i < 7; i++) rows.topOf(i)],
      [
        0,
        40,
        180,
        220,
        260,
        330,
        370,
      ],
    );
    expect(rows.extentOf(7), 7 * 40 + 130 + 16);
    for (var i = 0; i < 7; i++) {
      expect(rows.rowsAbove(rows.offsetOf(i) + 10), i + 0.25);
    }
  });

  test('along a gap the count of rows stands still', () {
    const rows = GraphRows(
      rowHeight: 40,
      gaps: [(row: 1, height: 100)],
    );
    expect(rows.rowsAbove(80), 2);
    expect(rows.rowsAbove(130), 2);
    expect(rows.rowsAbove(180), 2);
    expect(rows.rowsAbove(200), 2.5);
  });
}
