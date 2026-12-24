import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';

void main() {
  test('decodes C-quoted rename paths and keeps their trailing spaces', () {
    final diff = DiffParser(
      ':100644 100644 1111111 2222222 R100\t'
      '"old\\tname "\t"caf\\303\\251\\\\name "\n'
      'diff --git "a/old\\tname " "b/caf\\303\\251\\\\name "\n'
      'similarity index 100%\n'
      'rename from "old\\tname "\n'
      'rename to "caf\\303\\251\\\\name "\n',
    ).parse().files.single;

    expect(diff.path, 'caf\u00e9\\name ');
    expect(diff.oldPath, 'old\tname ');
    expect(diff.changeKind, FileChangeKind.renamed);
  });

  test('uses the path headers and keeps spaces before Git’s tab', () {
    final diff = DiffParser(
      'diff --git a/a b/b  b/a b/b \n'
      '--- a/a b/b \t\n'
      '+++ b/a b/b \t\n'
      '@@ -1 +1 @@\n'
      '-old\n'
      '+new\n',
    ).parse().files.single;

    expect(diff.path, 'a b/b ');
    expect(diff.linesAdded, 1);
  });
}
