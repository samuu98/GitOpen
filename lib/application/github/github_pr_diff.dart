import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';

final _hunkHeader = RegExp(
  r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@',
);

/// The hunks of a file's patch, or of the hunk GitHub keeps with a comment.
List<DiffHunk> parseGitHubPatch(String patch) {
  final hunks = <DiffHunk>[];
  var lines = <DiffLine>[];
  var oldLine = 0;
  var newLine = 0;
  for (final raw in patch.split('\n')) {
    if (_hunkHeader.firstMatch(raw) case final hunk?) {
      oldLine = int.parse(hunk[1]!);
      newLine = int.parse(hunk[3]!);
      lines = [];
      hunks.add(
        DiffHunk(
          oldStart: oldLine,
          oldCount: int.parse(hunk[2] ?? '1'),
          newStart: newLine,
          newCount: int.parse(hunk[4] ?? '1'),
          header: raw.trimRight(),
          lines: lines,
        ),
      );
      continue;
    }
    if (hunks.isEmpty || raw.isEmpty || raw.startsWith(r'\')) continue;
    final content = raw.substring(
      1,
      raw.length > 1 && raw.endsWith('\r') ? raw.length - 1 : null,
    );
    lines.add(switch (raw[0]) {
      '+' => DiffLine(
        kind: DiffLineKind.addition,
        content: content,
        newLine: newLine++,
      ),
      '-' => DiffLine(
        kind: DiffLineKind.deletion,
        content: content,
        oldLine: oldLine++,
      ),
      _ => DiffLine(
        kind: DiffLineKind.context,
        content: content,
        oldLine: oldLine++,
        newLine: newLine++,
      ),
    });
  }
  return hunks;
}
