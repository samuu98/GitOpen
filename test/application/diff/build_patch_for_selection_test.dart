import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';

const _context = DiffLine(
  kind: DiffLineKind.context,
  content: 'a',
  oldLine: 1,
  newLine: 1,
);
const _old = DiffLine(kind: DiffLineKind.deletion, content: 'b', oldLine: 2);
const _new = DiffLine(kind: DiffLineKind.addition, content: 'X', newLine: 2);
const _tail = DiffLine(kind: DiffLineKind.addition, content: 'c', newLine: 3);

FileDiff _file({DiffLine deletion = _old, int start = 1}) => FileDiff(
  path: 'f.txt',
  changeKind: FileChangeKind.modified,
  isBinary: false,
  linesAdded: 2,
  linesDeleted: 1,
  hunks: [
    DiffHunk(
      oldStart: start,
      oldCount: 2,
      newStart: start,
      newCount: 3,
      header: '@@ -$start,2 +$start,3 @@',
      lines: [_context, deletion, _new, _tail],
    ),
  ],
);

void main() {
  test('all changed lines reproduce the whole file hunk', () {
    final patch = buildSelectionPatch(_file(), {_old, _new, _tail});
    expect(patch, endsWith('@@ -1,2 +1,3 @@\n a\n-b\n+X\n+c\n'));
  });

  test('forward selection drops unselected additions', () {
    final patch = buildSelectionPatch(_file(), {_old, _new});
    expect(patch, endsWith('@@ -1,2 +1,2 @@\n a\n-b\n+X\n'));
  });

  test('forward selection retains unselected deletions', () {
    final patch = buildSelectionPatch(_file(), {_new, _tail});
    expect(patch, endsWith('@@ -1,2 +1,4 @@\n a\n b\n+X\n+c\n'));
  });

  test('reverse selection retains unselected additions', () {
    final patch = buildSelectionPatch(_file(), {_old, _new}, reverse: true);
    expect(patch, endsWith('@@ -1,3 +1,3 @@\n a\n-b\n+X\n-c\n+c\n'));
  });

  test('refuses empty, context, unrelated, and incomplete selections', () {
    for (final (file, lines) in [
      (_file(), <DiffLine>{}),
      (_file(), {_context}),
      (
        _file(),
        {const DiffLine(kind: DiffLineKind.addition, content: 'other')},
      ),
      (_file(start: 2), {_old}),
    ]) {
      expect(() => buildSelectionPatch(file, lines), throwsFormatException);
    }
  });

  test('refuses a selection that puts an unterminated line before the end', () {
    final file = _file(
      deletion: const DiffLine(
        kind: DiffLineKind.deletion,
        content: 'b',
        oldLine: 2,
        noNewlineAtEof: true,
      ),
    );
    expect(
      () => buildSelectionPatch(file, {_new}),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Select the whole hunk',
        ),
      ),
    );
    expect(matchesPatchDiff(_file(), file), isFalse);
  });
}
