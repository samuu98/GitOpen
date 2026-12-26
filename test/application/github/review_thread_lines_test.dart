import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/application/github/review_thread_lines.dart';
import 'package:gitopen/domain/diff/diff_line.dart';

/// Old 1 to 4 and 20 to 21, new 1 to 5 and 21 to 22.
const _patch =
    '@@ -1,4 +1,5 @@\n'
    ' one\n'
    '-two\n'
    '-three\n'
    '+TWO\n'
    '+THREE\n'
    '+extra\n'
    ' four\n'
    '@@ -20,2 +21,2 @@\n'
    ' twenty\n'
    '-end\n'
    '+END';

final _hunks = parseGitHubPatch(_patch);

ReviewThread _thread(
  String id, {
  DiffAnchor? anchor,
  DiffAnchor? original,
  bool onFile = false,
  bool outdated = false,
  String diffHunk = '',
}) => ReviewThread(
  id: id,
  path: 'lib/tide.dart',
  anchor: anchor,
  originalAnchor: original ?? anchor,
  isOnFile: onFile,
  isOutdated: outdated,
  comments: [
    ReviewThreadComment(
      id: '$id-1',
      author: 'ada',
      body: '',
      createdAt: DateTime.utc(2026),
      htmlUrl: '',
      diffHunk: diffHunk,
    ),
  ],
);

List<String> _read(Iterable<DiffLine> lines) => [
  for (final line in lines) line.content,
];

void main() {
  test('a thread is under its line, on its own side', () {
    final placement = placeThreads(_hunks, [
      _thread('new', anchor: const DiffAnchor(line: 2, side: 'RIGHT')),
      _thread('old', anchor: const DiffAnchor(line: 2, side: 'LEFT')),
      _thread('context', anchor: const DiffAnchor(line: 5, side: 'RIGHT')),
      _thread('old context', anchor: const DiffAnchor(line: 4, side: 'LEFT')),
      _thread('second', anchor: const DiffAnchor(line: 22, side: 'RIGHT')),
    ]);

    expect(placement.atTop, isEmpty);
    expect(
      {
        for (final MapEntry(:key, :value) in placement.underLines.entries)
          key: [for (final thread in value) thread.id],
      },
      {
        (0, 3): ['new'],
        (0, 1): ['old'],
        (0, 6): ['context', 'old context'],
        (1, 2): ['second'],
      },
    );
    expect(placement.inOrder.map((t) => t.id), [
      'old',
      'new',
      'context',
      'old context',
      'second',
    ]);
  });

  test('a range is under its last line', () {
    const range = DiffAnchor(line: 4, side: 'RIGHT', startLine: 2);
    final placement = placeThreads(_hunks, [_thread('range', anchor: range)]);

    expect(placement.underLines.keys, [(0, 5)]);
    expect(_read(linesOf(_hunks, range)), ['TWO', 'THREE', 'extra']);
  });

  test('a range on one side leaves out the lines of the other', () {
    expect(
      _read(
        linesOf(
          _hunks,
          const DiffAnchor(line: 2, side: 'RIGHT', startLine: 1),
        ),
      ),
      ['one', 'TWO'],
    );
    expect(
      _read(
        linesOf(
          _hunks,
          const DiffAnchor(
            line: 2,
            side: 'RIGHT',
            startLine: 3,
            startSide: 'LEFT',
          ),
        ),
      ),
      ['three', 'TWO'],
    );
  });

  test('on the file, outdated or off the diff, a thread is at the top', () {
    final placement = placeThreads(_hunks, [
      _thread('file', onFile: true),
      _thread(
        'outdated',
        outdated: true,
        original: const DiffAnchor(line: 2, side: 'RIGHT'),
      ),
      _thread('far', anchor: const DiffAnchor(line: 400, side: 'RIGHT')),
    ]);

    expect(placement.underLines, isEmpty);
    expect(placement.atTop.map((t) => t.id), ['file', 'outdated', 'far']);
    expect(placeThreads(const [], placement.atTop).atTop, hasLength(3));
  });

  test('an outdated thread shows the lines it was written on', () {
    const hunk = '@@ -8,6 +8,6 @@\n a\n b\n c\n d\n-e\n+E\n+F';
    List<String> written(DiffAnchor? anchor) =>
        _read(linesWrittenOn(_thread('t', original: anchor, diffHunk: hunk)));

    expect(written(const DiffAnchor(line: 13, side: 'RIGHT')), [
      'd',
      'e',
      'E',
      'F',
    ]);
    expect(
      written(const DiffAnchor(line: 13, side: 'RIGHT', startLine: 8)),
      ['a', 'b', 'c', 'd', 'e', 'E', 'F'],
    );
    // Without a place, the end of the hunk is the line of the comment.
    expect(written(null), ['d', 'e', 'E', 'F']);
    expect(linesWrittenOn(_thread('t')), isEmpty);
  });

  test('a suggestion replaces the new lines of its range', () {
    const hunk = '@@ -8,2 +8,3 @@\n a\n-b\n+B\n+C';
    final thread = _thread(
      't',
      original: const DiffAnchor(line: 10, side: 'RIGHT', startLine: 8),
      diffHunk: hunk,
    );

    final change = suggestedChange(thread, 'x\ny');

    expect(
      [for (final line in change) (line.kind, line.content)],
      [
        (DiffLineKind.deletion, 'a'),
        (DiffLineKind.deletion, 'B'),
        (DiffLineKind.deletion, 'C'),
        (DiffLineKind.addition, 'x'),
        (DiffLineKind.addition, 'y'),
      ],
    );
    expect(change.first.oldLine, 8);
    expect(change.last.newLine, 9);
    // An empty one takes the lines away.
    expect(
      suggestedChange(thread, '').map((l) => l.kind).toSet(),
      {DiffLineKind.deletion},
    );
    expect(suggestedChange(_thread('t'), 'x').single.content, 'x');
  });

  test('picked lines become an anchor, in any order', () {
    final lines = _hunks.first.lines;
    expect(anchorOf(lines, 1, 1), const DiffAnchor(line: 2, side: 'LEFT'));
    expect(anchorOf(lines, 6, 6), const DiffAnchor(line: 5, side: 'RIGHT'));
    const range = DiffAnchor(
      line: 3,
      side: 'RIGHT',
      startLine: 3,
      startSide: 'LEFT',
    );
    expect(anchorOf(lines, 2, 4), range);
    expect(anchorOf(lines, 4, 2), range);
  });

  group('a draft follows its lines', () {
    const anchor = DiffAnchor(line: 4, side: 'RIGHT', startLine: 3);
    test('where they were', () {
      expect(followAnchor(_hunks, anchor, _hunks), anchor);
    });

    test('where they moved', () {
      final moved = parseGitHubPatch(
        '@@ -1,2 +1,7 @@\n+zero\n one\n-two\n-three\n+TWO\n+THREE\n+extra\n'
        ' four',
      );
      expect(
        followAnchor(moved, anchor, _hunks),
        const DiffAnchor(line: 5, side: 'RIGHT', startLine: 4),
      );
    });

    test('nowhere, once they are gone or in two places', () {
      expect(
        followAnchor(parseGitHubPatch('@@ -1 +1 @@\n one'), anchor, _hunks),
        isNull,
      );
      expect(
        followAnchor(
          parseGitHubPatch('@@ -1 +1,6 @@\n+a\n+}\n+b\n+a\n+}\n+b'),
          const DiffAnchor(line: 9, side: 'RIGHT'),
          parseGitHubPatch('@@ -7 +8,3 @@\n+a\n+}\n+b'),
        ),
        isNull,
      );
    });

    const brace = DiffAnchor(line: 3, side: 'RIGHT');
    final functions = parseGitHubPatch(
      '@@ -1 +1,6 @@\n+int low() {\n+  return 1;\n+}\n'
      '+int high() {\n+  return 9;\n+}',
    );

    test('not to another line that reads the same in its place', () {
      // The function it closed is gone, and the next one moved up.
      expect(
        followAnchor(
          parseGitHubPatch('@@ -1 +1,3 @@\n+int high() {\n+  return 9;\n+}'),
          brace,
          functions,
        ),
        isNull,
      );
    });

    test('by the lines around it, when others read the same', () {
      expect(
        followAnchor(
          parseGitHubPatch(
            '@@ -1 +1,9 @@\n+int none() {\n+  return 0;\n+}\n'
            '+int low() {\n+  return 1;\n+}\n'
            '+int high() {\n+  return 9;\n+}',
          ),
          brace,
          functions,
        ),
        const DiffAnchor(line: 6, side: 'RIGHT'),
      );
    });

    test('in a hunk that did not change, however often it reads the same', () {
      const twice = '@@ -1 +1,6 @@\n+a\n+}\n+b\n+a\n+}\n+b';
      const anchor = DiffAnchor(line: 2, side: 'RIGHT');
      expect(
        followAnchor(
          parseGitHubPatch('$twice\n@@ -20 +25,2 @@\n+new\n+more'),
          anchor,
          parseGitHubPatch(twice),
        ),
        anchor,
      );
    });

    test('over lines of both sides', () {
      const both = DiffAnchor(
        line: 3,
        side: 'RIGHT',
        startLine: 3,
        startSide: 'LEFT',
      );
      expect(
        followAnchor(
          parseGitHubPatch(
            '@@ -1,4 +1,6 @@\n+zero\n one\n-two\n-three\n+TWO\n+THREE\n'
            '+extra\n four',
          ),
          both,
          _hunks,
        ),
        const DiffAnchor(
          line: 4,
          side: 'RIGHT',
          startLine: 3,
          startSide: 'LEFT',
        ),
      );
    });
  });

  test('names where something is', () {
    expect(describeAnchor(null), 'the whole file');
    expect(
      describeAnchor(const DiffAnchor(line: 12, side: 'RIGHT')),
      'line 12',
    );
    expect(
      describeAnchor(const DiffAnchor(line: 12, side: 'RIGHT', startLine: 9)),
      'lines 9 to 12',
    );
    expect(
      describeAnchor(const DiffAnchor(line: 4, side: 'LEFT')),
      'old line 4',
    );
  });
}
