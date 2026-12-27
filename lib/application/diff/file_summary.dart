import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';

final _pointer = RegExp(
  r'^version https://git-lfs\.github\.com/spec/v1\r?\n'
  r'oid sha256:[0-9a-f]{64}\r?\nsize (0|[1-9][0-9]*)(?:\r?\n)?$',
);

String? _lfs(String text) {
  final match = _pointer.firstMatch(text);
  if (match == null) return null;
  final size = int.tryParse(match[1]!);
  return size == null ? null : 'Stored in Git LFS · ${formatBytes(size)}';
}

/// A pointer is short ASCII, even when the file it names is a large image.
String? lfsSummary(List<int> bytes) =>
    bytes.length < 1024 ? _lfs(String.fromCharCodes(bytes)) : null;

/// A file whose changes are better described than shown as patch lines.
String? fileSummary(FileDiff file) {
  if (file.truncated) return file.summary;
  if (file.isBinary || file.hunks.isEmpty) return null;
  final pointer = _pointerChange(file);
  if (pointer != null) return pointer;
  if (file.linesAdded == 0 ||
      file.linesAdded != file.linesDeleted ||
      file.hunks.any((h) => h.oldCount != h.newCount)) {
    return null;
  }
  Iterable<String> side(DiffLineKind skip) sync* {
    for (final hunk in file.hunks) {
      for (final line in hunk.lines) {
        if (line.kind != skip) {
          yield line.noNewlineAtEof ? line.content : '${line.content}\n';
        }
      }
    }
  }

  return lineEndingChange(
    side(DiffLineKind.addition),
    side(DiffLineKind.deletion),
  );
}

String? _pointerChange(FileDiff file) {
  if (file.hunks.length != 1) return null;
  final hunk = file.hunks.single;
  final deleted = file.changeKind == FileChangeKind.deleted;
  if ((deleted ? hunk.oldStart : hunk.newStart) != 1 ||
      (deleted ? hunk.oldCount : hunk.newCount) != 3) {
    return null;
  }
  final skip = deleted ? DiffLineKind.addition : DiffLineKind.deletion;
  return _lfs(
    hunk.lines.where((l) => l.kind != skip).map((l) => l.content).join('\n'),
  );
}

/// Compares lines with their terminators. A missing final newline or a
/// lone carriage return is a text edit and still needs the ordinary view.
String? lineEndingChange(Iterable<String> before, Iterable<String> after) {
  final next = after.iterator;
  var toLf = false;
  var toCrlf = false;
  for (final old in before) {
    if (!next.moveNext()) return null;
    final now = next.current;
    if (now == old) continue;
    if (!old.endsWith('\n') || !now.endsWith('\n')) return null;
    if (old.endsWith('\r\n') == now.endsWith('\r\n')) return null;
    if (old.replaceFirst('\r\n', '\n') != now.replaceFirst('\r\n', '\n')) {
      return null;
    }
    if (old.endsWith('\r\n')) {
      toLf = true;
    } else {
      toCrlf = true;
    }
  }
  if (next.moveNext()) return null;
  return switch ((toLf, toCrlf)) {
    (false, false) => null,
    (true, false) => 'Only line endings changed: CRLF to LF',
    (false, true) => 'Only line endings changed: LF to CRLF',
    (true, true) => 'Only line endings changed',
  };
}
