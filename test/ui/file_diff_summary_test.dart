import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/diff_cap.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/ui/bottom_panel/diff_view.dart';

import '../_helpers/diff_view_harness.dart';

const _entry = WorkingFileEntry(
  path: 'map.png',
  indexState: WorkingFileState.unmodified,
  workingTreeState: WorkingFileState.untracked,
);

Future<void> _show(WidgetTester tester, String patch) async {
  final diff = DiffParser(patch).parse();
  await tester.pumpWidget(
    wrapWithApp(
      DiffView(repo: testRepo(), sha: CommitSha('a' * 40)),
      overrides: [
        gitReadOperationsProvider.overrideWithValue(FakeDiffReadOps(diff)),
      ],
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  const endings =
      'diff --git a/a.txt b/a.txt\n'
      '--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n'
      '-one\r\n-two\r\n+one\n+two\n';
  const notice = 'Only line endings changed: CRLF to LF';

  test('Changes names line endings only when every edit agrees', () {
    SheetFile sheet(String patch) => composeFile(
      path: 'a.txt',
      entries: const [
        WorkingFileEntry(
          path: 'a.txt',
          indexState: WorkingFileState.unmodified,
          workingTreeState: WorkingFileState.modified,
        ),
      ],
      unstaged: DiffParser(patch).parse().files.single,
    );
    expect(sheet(endings).note, notice);
    expect(sheet(endings).blocks, isEmpty);
    expect(sheet(endings.replaceFirst('+two', '+two ')).blocks, isNotEmpty);
    expect(sheet('$endings\\ No newline at end of file\n').blocks, isNotEmpty);
    final other = endings.replaceFirst(
      '-one\r\n-two\r\n+one\n+two\n',
      '-one\n-two\n+one\r\n+two\r\n',
    );
    expect(sheet(other).note, 'Only line endings changed: LF to CRLF');
  });

  test('the line limit keeps the explanation for a whole-file change', () {
    final diff = capDiffResult(DiffParser(endings).parse(), maxLines: 2);
    final file = composeFile(
      path: 'a.txt',
      entries: const [_entry],
      unstaged: diff.files.single,
    );
    expect(file.note, notice);
  });

  testWidgets('a commit replaces the line endings patch with words', (
    tester,
  ) async {
    await _show(tester, endings);
    expect(find.text(notice), findsOneWidget);
    expect(find.textContaining('two'), findsNothing);
  });

  const version = 'version https://git-lfs.github.com/spec/v1';
  final oid = 'oid sha256:${'a' * 64}';
  final pointer = '$version\n$oid\nsize 2097152\n';
  const summary = 'Stored in Git LFS · 2.0 MB';
  final added =
      'diff --git a/map.png b/map.png\n'
      'new file mode 100644\n--- /dev/null\n+++ b/map.png\n'
      '@@ -0,0 +1,3 @@\n+$version\n+$oid\n+size 2097152\n';

  test('Changes takes an LFS pointer as a file, never three lines', () {
    final staged = composeFile(
      path: _entry.path,
      entries: const [_entry],
      staged: DiffParser(added).parse().files.single,
    );
    expect(staged.note, summary);
    expect(staged.byLine, isFalse);
    expect(staged.blocks, isEmpty);
  });

  test('a new LFS pointer needs a valid object, size and no other text', () {
    SheetFile read(String text) {
      final bytes = Uint8List.fromList(utf8.encode(text));
      return untrackedFile(_entry, bytes, bytes.length);
    }

    expect(read(pointer).note, summary);
    for (final invalid in [
      '${pointer}extra\n',
      pointer.replaceFirst(oid, 'oid sha256:abcd'),
      pointer.replaceFirst('2097152', '-1'),
      pointer.replaceFirst('2097152', '99999999999999999999'),
      pointer.replaceFirst('v1', 'v2'),
    ]) {
      expect(read(invalid).blocks, isNotEmpty);
    }
  });

  testWidgets('a commit shows the new LFS size from context and changes', (
    tester,
  ) async {
    await _show(
      tester,
      'diff --git a/map.png b/map.png\n'
      '--- a/map.png\n+++ b/map.png\n@@ -1,3 +1,3 @@\n'
      ' $version\n-oid sha256:${'b' * 64}\n-size 1000\n+$oid\n+size 2097152\n',
    );
    expect(find.text(summary), findsOneWidget);
    expect(find.textContaining('oid sha256'), findsNothing);
  });
}
