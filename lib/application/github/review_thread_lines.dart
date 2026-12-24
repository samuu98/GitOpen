import 'dart:math' as math;

import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';

/// The number of [line] on a side of the diff, or null when it is not there.
int? lineNumberOn(String side, DiffLine line) => side == 'LEFT'
    ? (line.kind == DiffLineKind.addition ? null : line.oldLine)
    : (line.kind == DiffLineKind.deletion ? null : line.newLine);

/// The side GitHub takes a comment on [line] from.
String commentSideOf(DiffLine line) =>
    line.kind == DiffLineKind.deletion ? 'LEFT' : 'RIGHT';

/// The anchor of a comment on the lines [from] to [to] of a hunk, in any order.
DiffAnchor anchorOf(List<DiffLine> lines, int from, int to) {
  final first = lines[math.min(from, to)];
  final last = lines[math.max(from, to)];
  final side = commentSideOf(last);
  if (from == to) {
    return DiffAnchor(line: lineNumberOn(side, last)!, side: side);
  }
  final startSide = commentSideOf(first);
  return DiffAnchor(
    line: lineNumberOn(side, last)!,
    side: side,
    startLine: lineNumberOn(startSide, first),
    startSide: startSide,
  );
}

/// Where [anchor] is in [hunks]: the hunk, its first line and its last. Null
/// when its last line is not in the diff.
(int hunk, int first, int last)? findAnchor(
  List<DiffHunk> hunks,
  DiffAnchor anchor,
) {
  for (final (h, hunk) in hunks.indexed) {
    final last = hunk.lines.indexWhere(
      (line) => lineNumberOn(anchor.side, line) == anchor.line,
    );
    if (last < 0) continue;
    final start = anchor.startLine;
    if (start == null) return (h, last, last);
    final first = hunk.lines.indexWhere(
      (line) => lineNumberOn(anchor.startSide, line) == start,
    );
    // A range that began in another hunk starts with this one.
    return (h, first < 0 || first > last ? 0 : first, last);
  }
  return null;
}

/// The lines [anchor] is about. A range on one side leaves out the lines of the
/// other that stand between.
List<DiffLine> linesOf(List<DiffHunk> hunks, DiffAnchor anchor) {
  final found = findAnchor(hunks, anchor);
  if (found == null) return const [];
  final (h, first, last) = found;
  return [
    for (final line in hunks[h].lines.getRange(first, last + 1))
      if (anchor.startSide != anchor.side ||
          lineNumberOn(anchor.side, line) != null)
        line,
  ];
}

/// Where the threads of one file stand in its diff.
final class ThreadPlacement {
  const ThreadPlacement({required this.underLines, required this.atTop});

  /// By hunk and by the last line they are about.
  final Map<(int hunk, int line), List<ReviewThread>> underLines;

  /// Under the name of the file: on the whole file, or on lines that are not in
  /// the diff any more.
  final List<ReviewThread> atTop;

  /// Every thread, top to bottom.
  List<ReviewThread> get inOrder {
    final places = underLines.keys.toList()
      ..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    return [...atTop, for (final place in places) ...underLines[place]!];
  }
}

ThreadPlacement placeThreads(
  List<DiffHunk> hunks,
  Iterable<ReviewThread> threads,
) {
  final underLines = <(int, int), List<ReviewThread>>{};
  final atTop = <ReviewThread>[];
  for (final thread in threads) {
    final anchor = thread.isOnFile ? null : thread.anchor;
    final found = anchor == null ? null : findAnchor(hunks, anchor);
    if (found == null) {
      atTop.add(thread);
    } else {
      (underLines[(found.$1, found.$3)] ??= []).add(thread);
    }
  }
  return ThreadPlacement(underLines: underLines, atTop: atTop);
}

/// Lines shown before the one a comment was written on.
const _linesBefore = 3;

/// The lines [thread] was written on, with a few before them, as they were.
List<DiffLine> linesWrittenOn(ReviewThread thread) {
  final hunks = parseGitHubPatch(thread.comments.first.diffHunk);
  if (hunks.isEmpty) return const [];
  final anchor = thread.originalAnchor;
  final found = anchor == null ? null : findAnchor(hunks, anchor);
  // GitHub ends the hunk of a comment at its line.
  final (h, first, last) =
      found ?? (hunks.length - 1, 1 << 30, hunks.last.lines.length - 1);
  return hunks[h].lines.sublist(
    math.max(0, math.min(first, last - _linesBefore)),
    last + 1,
  );
}

/// A suggested change as a diff: the lines it replaces, then [code].
List<DiffLine> suggestedChange(ReviewThread thread, String code) {
  final anchor = thread.originalAnchor;
  final replaced = anchor == null || anchor.side == 'LEFT'
      ? const <DiffLine>[]
      : linesOf(
          parseGitHubPatch(thread.comments.first.diffHunk),
          anchor,
        ).where((line) => line.kind != DiffLineKind.deletion).toList();
  final start = replaced.firstOrNull?.newLine;
  return [
    for (final line in replaced)
      DiffLine(
        kind: DiffLineKind.deletion,
        content: line.content,
        oldLine: line.newLine,
      ),
    if (code.isNotEmpty)
      for (final (i, line) in code.split('\n').indexed)
        DiffLine(
          kind: DiffLineKind.addition,
          content: line,
          newLine: start == null ? null : start + i,
        ),
  ];
}

/// Where [anchor], put on lines reading [written], is in a diff that may have
/// changed since. Null when those lines are gone or are there more than once.
DiffAnchor? followAnchor(
  List<DiffHunk> hunks,
  DiffAnchor anchor,
  List<String> written,
) {
  bool reads(Iterable<DiffLine> lines) {
    var i = 0;
    for (final line in lines) {
      if (i >= written.length || line.content != written[i++]) return false;
    }
    return i == written.length;
  }

  if (reads(linesOf(hunks, anchor))) return anchor;
  final side = anchor.side;
  if (anchor.startSide != side || written.isEmpty) return null;
  DiffAnchor? found;
  for (final hunk in hunks) {
    final lines = [
      for (final line in hunk.lines)
        if (lineNumberOn(side, line) != null) line,
    ];
    for (var at = 0; at + written.length <= lines.length; at++) {
      if (!reads(lines.getRange(at, at + written.length))) continue;
      if (found != null) return null;
      found = DiffAnchor(
        line: lineNumberOn(side, lines[at + written.length - 1])!,
        side: side,
        startLine: written.length == 1 ? null : lineNumberOn(side, lines[at]),
      );
    }
  }
  return found;
}

/// "line 12", "lines 9 to 12", or "old line 4" for a line that is taken away.
String describeAnchor(DiffAnchor? anchor) {
  if (anchor == null) return 'the whole file';
  final DiffAnchor(:line, :side, :startLine, :startSide) = anchor;
  final old = side == 'LEFT' ? 'old ' : '';
  if (startLine == null) return '${old}line $line';
  return startSide == side
      ? '${old}lines $startLine to $line'
      : '${startSide == 'LEFT' ? 'old ' : ''}line $startLine to '
            '${old}line $line';
}
