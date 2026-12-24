import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:path/path.dart' as p;

const patchReviewMessage = 'The diff changed. Review it again before applying.';
const wholeFilePatchContext = 1000000;

bool canSelectPatch(FileDiff file) =>
    file.changeKind == FileChangeKind.modified &&
    !file.isBinary &&
    !file.truncated &&
    file.path.isNotEmpty &&
    !p.isAbsolute(file.path) &&
    !p.split(file.path).contains('..') &&
    !file.path.contains('\u0000');

bool canSelectHunk(DiffHunk hunk) =>
    hunk.lines.every((line) => !line.content.contains('\uFFFD'));

Iterable<DiffLine> changedLines(FileDiff file) =>
    file.hunks.expand((hunk) => hunk.lines).where(_isChange);

bool _isChange(DiffLine line) => line.kind != DiffLineKind.context;

bool matchesPatchDiff(FileDiff shown, FileDiff fresh) =>
    canSelectPatch(shown) &&
    canSelectPatch(fresh) &&
    shown.path == fresh.path &&
    const IterableEquality<DiffLine>().equals(
      changedLines(shown),
      changedLines(fresh),
    );

/// Reconstructs the side that a whole-file patch expects to find.
String? wholeFilePatchPreimage(FileDiff file, {required bool reverse}) {
  if (!canSelectPatch(file) || file.hunks.length != 1) return null;
  final hunk = file.hunks.single;
  final start = reverse ? hunk.newStart : hunk.oldStart;
  final count = reverse ? hunk.newCount : hunk.oldCount;
  if (start != (count == 0 ? 0 : 1)) return null;

  final excluded = reverse ? DiffLineKind.deletion : DiffLineKind.addition;
  final output = StringBuffer();
  var ended = false;
  for (final line in hunk.lines) {
    if (line.kind == excluded) continue;
    if (ended) return null;
    output.write(line.content);
    ended = line.noNewlineAtEof;
    if (!ended) output.writeln();
  }
  return output.toString();
}

/// Builds one whole-file hunk with the complete preimage for validation.
/// Reverse application uses the new side as its preimage.
String buildSelectionPatch(
  FileDiff wholeFile,
  Set<DiffLine> selected, {
  bool reverse = false,
}) {
  if (!canSelectPatch(wholeFile) ||
      wholeFile.hunks.length != 1 ||
      selected.isEmpty ||
      wholeFile.path.contains('\uFFFD')) {
    throw const FormatException(patchReviewMessage);
  }
  final hunk = wholeFile.hunks.single;
  final lines = hunk.lines;
  final changed = lines.where(_isChange).toSet();
  if (!canSelectHunk(hunk) ||
      !changed.containsAll(selected) ||
      hunk.oldStart != (hunk.oldCount == 0 ? 0 : 1) ||
      hunk.newStart != (hunk.newCount == 0 ? 0 : 1) ||
      lines.reversed.takeWhile((line) => !_isChange(line)).length >=
          wholeFilePatchContext) {
    throw const FormatException(patchReviewMessage);
  }

  final body = StringBuffer();
  var oldCount = 0;
  var newCount = 0;
  var oldEof = false;
  var newEof = false;
  DiffLine? tail;

  void writeLine(String prefix, DiffLine line) {
    body.writeln('$prefix${line.content}');
    if (line.noNewlineAtEof) body.writeln(r'\ No newline at end of file');
  }

  for (final line in lines) {
    var kind = line.kind;
    if (_isChange(line) && !selected.contains(line)) {
      final retained = reverse ? DiffLineKind.addition : DiffLineKind.deletion;
      if (kind != retained) continue;
      kind = DiffLineKind.context;
    }
    if (kind != DiffLineKind.addition) {
      if (oldEof) throw const FormatException('Select the whole hunk');
      oldCount++;
      oldEof = line.noNewlineAtEof;
    }
    if (kind != DiffLineKind.deletion) {
      if (newEof) throw const FormatException('Select the whole hunk');
      newCount++;
      newEof = line.noNewlineAtEof;
    }
    if (tail != null) writeLine(' ', tail);
    tail = null;
    switch (kind) {
      case DiffLineKind.context:
        tail = line;
      case DiffLineKind.addition:
        writeLine('+', line);
      case DiffLineKind.deletion:
        writeLine('-', line);
    }
  }
  // Git treats a hunk without trailing context as reaching the end of the
  // file. Copy the last unchanged line to both sides to anchor that boundary.
  if (tail != null) {
    writeLine('-', tail);
    writeLine('+', tail);
  }

  final oldPath = _quotePath('a/${wholeFile.path}');
  final newPath = _quotePath('b/${wholeFile.path}');
  return 'diff --git $oldPath $newPath\n'
      '--- $oldPath\n'
      '+++ $newPath\n'
      '@@ -${oldCount == 0 ? 0 : 1},$oldCount '
      '+${newCount == 0 ? 0 : 1},$newCount @@\n'
      '$body';
}

String _quotePath(String path) {
  final result = StringBuffer('"');
  for (final byte in utf8.encode(path)) {
    if (byte < 32 || byte >= 127) {
      result
        ..write(r'\')
        ..write(byte.toRadixString(8).padLeft(3, '0'));
    } else {
      if (byte == 34 || byte == 92) result.write(r'\');
      result.writeCharCode(byte);
    }
  }
  return (result..write('"')).toString();
}
