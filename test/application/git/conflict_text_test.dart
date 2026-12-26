import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';

Uint8List _utf16(String text, {required bool little}) => Uint8List.fromList([
  if (little) ...[0xFF, 0xFE] else ...[0xFE, 0xFF],
  for (final unit in text.codeUnits)
    if (little) ...[unit, 0] else ...[0, unit],
]);

void main() {
  /// [bytes] with its conflicts resolved to our side.
  List<int> resolve(List<int> bytes) {
    final text = ConflictText.decode(Uint8List.fromList(bytes));
    final segments = const MergeConflictParser().parse(text.text);
    return text.encode(
      assembleResolution(segments, {
        for (final (i, segment) in segments.indexed)
          if (segment is ConflictSegment) i: Choice.ours,
      }),
    );
  }

  const conflict = '<<<<<<< HEAD\nA\n=======\nB\n>>>>>>> x\n';

  for (final (name, before, after) in [
    ('UTF-8', utf8.encode('é\n'), utf8.encode('漢\nend\n')),
    ('UTF-8 with a mark', utf8.encode('\uFEFFé\n'), utf8.encode('漢')),
    ('Latin-1', latin1.encode('é\n'), latin1.encode('naïve\n')),
    (
      'every byte but 0',
      [
        for (var i = 1; i < 256; i++)
          if (i != 0x3C) i,
        10,
      ],
      [0x80, 0xFF],
    ),
    ('CRLF', utf8.encode('a\r\nb\r\n'), utf8.encode('c\r\n')),
    ('mixed line endings', utf8.encode('a\r\nb\nc\rd\n'), utf8.encode('e\r\n')),
    ('no final newline', utf8.encode('a\n'), utf8.encode('b')),
    ('Unicode line separators', utf8.encode('a\u2028b\u0085\n'), <int>[]),
  ]) {
    test('$name: every byte outside the conflict is kept', () {
      expect(
        resolve([...before, ...utf8.encode(conflict), ...after]),
        [...before, ...utf8.encode('A\n'), ...after],
      );
    });
  }

  test('a file that cannot be written back the same is refused', () {
    for (final bytes in [
      _utf16(conflict, little: true),
      _utf16(conflict, little: false),
      Uint8List.fromList([...utf8.encode(conflict), 0]),
    ]) {
      expect(() => ConflictText.decode(bytes), throwsFormatException);
    }
  });

  test('withoutAddedNewline takes away only what Git added', () {
    for (final (resolved, side, expected) in [
      ('x\nA\n', 'x\nA', 'x\nA'),
      ('x\r\nA\r\n', 'x\r\nA', 'x\r\nA'),
      ('x\nA\n', 'x\nA\n', 'x\nA\n'),
      // The CR is the last byte of the side.
      ('x\nA\r\n', 'x\nA\r', 'x\nA\r'),
      ('x\r\nA\r\r\n', 'x\r\nA\r', 'x\r\nA\r'),
      // Not the text of that side.
      ('x\nA\n', 'x\nB', 'x\nA\n'),
      ('A\n', '', 'A\n'),
      ('', 'A', ''),
    ]) {
      expect(
        utf8.decode(
          withoutAddedNewline(utf8.encode(resolved), utf8.encode(side)),
        ),
        expected,
      );
    }
  });

  group('countConflictMarkers', () {
    int count(String text, [int size = 7]) =>
        countConflictMarkers(utf8.encode(text), size);

    test('counts every marker line', () {
      expect(count(conflict), 3);
      expect(count(conflict.replaceAll('\n', '\r\n')), 3);
      expect(count('\uFEFF$conflict'), 3);
      expect(count('<<<<<<<\na\n|||||||\nb\n=======\nc\n>>>>>>>'), 4);
    });

    test('one left over is enough', () {
      expect(count('a\n>>>>>>> x\n'), 1);
    });

    test('a line of = alone is a title', () {
      expect(count('Title\n=======\n'), 0);
      expect(count('Title\n=======\n>>>>>>> x\n'), 2);
    });

    test('only markers of the size asked', () {
      expect(count('<<<<<<<<< x\n<<<<<< x\n<<<<<<<x\n <<<<<<< x\n'), 0);
      expect(count('<<<<<<<<<< x\n<<<<<<< x\n', 10), 1);
    });

    test('and of one more, for a file renamed on both sides', () {
      expect(count('<<<<<<<< x\na\n========\nb\n>>>>>>>> y\n'), 3);
      expect(count('Title\n========\n$conflict'), 3);
    });

    test('looks inside UTF-16 as well', () {
      for (final little in [true, false]) {
        expect(countConflictMarkers(_utf16(conflict, little: little), 7), 3);
      }
    });

    test('an empty file has none', () => expect(count(''), 0));
  });

  group('carryChoices', () {
    List<Segment> parse(String text) => const MergeConflictParser().parse(text);
    String region(String ours) => conflict.replaceFirst('A', ours);

    test('drops the choice on a conflict that is there twice now', () {
      final before = parse('${region('a')}x\n${region('b')}');
      final after = parse('${region('b')}y\n${region('a')}z\n${region('a')}');
      expect(before, hasLength(3));
      expect(carryChoices(before, {0: Choice.ours, 2: Choice.both}, after), {
        0: Choice.both,
      });
    });

    test('keeps the order of equal conflicts', () {
      final before = parse('${region('a')}x\n${region('a')}');
      final after = parse('0\n${region('a')}x\n${region('a')}');
      expect(carryChoices(before, {2: Choice.theirs}, after), {
        3: Choice.theirs,
      });
    });
  });
}
