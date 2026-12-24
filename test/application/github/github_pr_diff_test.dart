import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/domain/diff/diff_line.dart';

void main() {
  test('parseGitHubPatch maps added and context lines', () {
    const patch = '@@ -1,2 +1,3 @@\n old\n+new\n same';

    final lines = parseGitHubPatch(patch).single.lines;

    expect(lines, hasLength(3));
    expect(lines[0].kind, DiffLineKind.context);
    expect(lines[0].oldLine, 1);
    expect(lines[0].newLine, 1);
    expect(lines[1].kind, DiffLineKind.addition);
    expect(lines[1].oldLine, isNull);
    expect(lines[1].newLine, 2);
    expect(lines[2].oldLine, 2);
    expect(lines[2].newLine, 3);
  });

  test('parseGitHubPatch maps deleted lines to the old file', () {
    const patch = '@@ -4,2 +4,1 @@\n keep\n-delete me';

    final deleted = parseGitHubPatch(patch).single.lines.last;

    expect(deleted.kind, DiffLineKind.deletion);
    expect(deleted.content, 'delete me');
    expect(deleted.oldLine, 5);
    expect(deleted.newLine, isNull);
  });

  test('parseGitHubPatch supports multiple hunks', () {
    const patch = '@@ -1 +1 @@ class A\n-a\n+b\n@@ -10 +10 @@\n c';

    final [first, second] = parseGitHubPatch(patch);

    expect(first.header, '@@ -1 +1 @@ class A');
    expect(first.lines.map((l) => l.content), ['a', 'b']);
    expect(second.lines.single.oldLine, 10);
    expect(second.lines.single.newLine, 10);
  });

  test('parseGitHubPatch leaves out what is not a line', () {
    const patch =
        '@@ -1,2 +1,2 @@\n \n-a\r\n+b\r\n\\ No newline at end of file\n';

    final lines = parseGitHubPatch(patch).single.lines;

    expect(lines.map((l) => l.content), ['', 'a', 'b']);
    expect(parseGitHubPatch(''), isEmpty);
    expect(parseGitHubPatch('Binary files differ'), isEmpty);
  });
}
