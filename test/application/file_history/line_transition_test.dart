import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/file_history/line_transition.dart';

/// Length of the longest common subsequence, the slow and sure way.
int _common(List<String> a, List<String> b) {
  var last = List.filled(b.length + 1, 0);
  for (final line in a) {
    final row = List.filled(b.length + 1, 0);
    for (var j = 0; j < b.length; j++) {
      row[j + 1] = line == b[j] ? last[j] + 1 : max(last[j + 1], row[j]);
    }
    last = row;
  }
  return last.last;
}

void _expectSound(List<String> a, List<String> b, List<int> pairs) {
  expect(pairs, hasLength(b.length));
  var last = -1;
  for (final (i, was) in pairs.indexed) {
    if (was < 0) continue;
    expect(was, greaterThan(last));
    expect(a[was], b[i]);
    last = was;
  }
}

void main() {
  group('matchLines', () {
    test('pairs the lines that stay', () {
      expect(matchLines(['a', 'b', 'c'], ['a', 'x', 'c', 'd']), [0, -1, 2, -1]);
      expect(matchLines([], ['a']), [-1]);
      expect(matchLines(['a'], []), isEmpty);
      expect(matchLines(['a', 'b'], ['b', 'a', 'b']), [-1, 0, 1]);
    });

    test('keeps as many lines as can be kept', () {
      final random = Random(7);
      for (var run = 0; run < 300; run++) {
        List<String> lines() => [
          for (var i = random.nextInt(30); i > 0; i--)
            String.fromCharCode(97 + random.nextInt(5)),
        ];
        final a = lines();
        final b = lines();
        final pairs = matchLines(a, b);
        _expectSound(a, b, pairs);
        expect(pairs.where((i) => i >= 0), hasLength(_common(a, b)));
      }
    });

    test('two versions far apart still pair around their own lines', () {
      // Every other line is new, more of them than edits are looked for.
      final a = [for (var i = 0; i < 3000; i++) 'line $i'];
      final b = [
        for (var i = 0; i < 3000; i++) ...['line $i', 'new $i'],
      ];
      final pairs = matchLines(a, b);
      _expectSound(a, b, pairs);
      expect(pairs.where((i) => i >= 0), hasLength(3000));
      expect(
        matchLines(
          [for (var i = 0; i < 1000; i++) 'a$i'],
          [for (var i = 0; i < 1000; i++) 'b$i'],
        ),
        everyElement(-1),
      );
    });
  });

  group('turnTowards', () {
    var id = 0;
    List<MovingLine<String>> turn(
      List<MovingLine<String>> shown,
      double progress,
      List<String> target,
    ) => turnTowards(
      shown,
      progress,
      target,
      textOf: (line) => line,
      nextId: () => id++,
    );
    List<(String, double, double)> plain(List<MovingLine<String>> lines) => [
      for (final line in lines) (line.line, line.from, line.to),
    ];

    test('lines arrive from nothing, leave to nothing, or stay', () {
      final first = turn(const [], 1, ['a', 'b']);
      expect(plain(first), [('a', 0, 1), ('b', 0, 1)]);
      final second = turn(first, 1, ['a', 'c']);
      expect(second.first.id, first.first.id);
      expect(
        plain(second),
        unorderedEquals([('a', 1.0, 1.0), ('b', 1.0, 0.0), ('c', 0.0, 1.0)]),
      );
    });

    test('a movement cut short goes on from where it is', () {
      final still = turn(const [], 1, ['a', 'b', 'c']);
      final leaving = turn(still, 1, ['a', 'c']);
      final back = turn(leaving, 0.25, ['a', 'b', 'c']);
      expect(plain(back), [('a', 1, 1), ('b', 0.75, 1), ('c', 1, 1)]);
      expect(back[1].id, still[1].id);
    });

    test('forgets the lines that are gone', () {
      final still = turn(const [], 1, ['a', 'b']);
      final leaving = turn(still, 1, ['a']);
      expect(plain(turn(leaving, 1, ['a'])), [('a', 1, 1)]);
    });

    test('what is there at the end is the target, whatever came before', () {
      final random = Random(3);
      var shown = <MovingLine<String>>[];
      for (var step = 0; step < 200; step++) {
        final target = [
          for (var i = random.nextInt(12); i > 0; i--) '${random.nextInt(6)}',
        ];
        shown = turn(shown, random.nextDouble(), target);
        expect(
          [
            for (final line in shown)
              if (line.to == 1) line.line,
          ],
          target,
        );
      }
    });
  });
}
