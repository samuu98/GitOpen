import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';

/// A line of the sheet, numbered as in the last commit and on disk.
final class SheetLine {
  const SheetLine(this.line, {this.taken = false, this.source});
  final DiffLine line;

  /// Whether the index has the change, that is, the next commit.
  final bool taken;

  /// The same line in [SheetFile.unstaged], for one that is not taken.
  final DiffLine? source;

  bool get isChange => line.kind != DiffLineKind.context;
}

/// Changes next to each other, with the lines around them.
final class SheetBlock {
  SheetBlock(this.lines);

  final List<SheetLine> lines;
  late final List<DiffLine> diffLines = [for (final l in lines) l.line];
  late final Map<DiffLine, SheetLine> _byLine = Map.identity()
    ..addEntries([for (final l in lines) MapEntry(l.line, l)]);

  SheetLine operator [](DiffLine line) => _byLine[line]!;

  Iterable<SheetLine> get changes => lines.where((l) => l.isChange);
}

/// A changed file with all its changes, in the next commit or not.
final class SheetFile {
  SheetFile({
    required this.path,
    required this.entries,
    this.blocks = const [],
    this.staged,
    this.unstaged,
    this.byLine = false,
    this.isBinary = false,
    this.truncated = false,
    this.note,
  });

  final String path;

  /// One entry, or two when a deleted file is there again, untracked.
  final List<WorkingFileEntry> entries;
  final List<SheetBlock> blocks;

  /// From the last commit to the index, and from the index to the disk.
  final FileDiff? staged;
  final FileDiff? unstaged;

  /// Whether a part of it can be taken; otherwise it is taken as one.
  final bool byLine;
  final bool isBinary;

  /// The rest of it is left out until asked for.
  final bool truncated;

  /// What to say of a file with no lines.
  final String? note;

  String? get oldPath => entries.map((e) => e.oldPath).nonNulls.firstOrNull;

  bool get isUntracked =>
      entries.any((e) => e.workingTreeState == WorkingFileState.untracked);

  bool get isConflicted => entries.any(
    (e) =>
        e.indexState == WorkingFileState.conflicted ||
        e.workingTreeState == WorkingFileState.conflicted,
  );

  /// The change since the last commit, whatever of it is taken.
  WorkingFileState get state {
    if (isConflicted) return WorkingFileState.conflicted;
    final index = entries.first.indexState;
    if (index != WorkingFileState.unmodified &&
        index != WorkingFileState.modified &&
        index != WorkingFileState.untracked) {
      return index;
    }
    final work = entries.last.workingTreeState;
    return work == WorkingFileState.unmodified ? index : work;
  }

  bool get inIndex => entries.any(
    (e) =>
        e.indexState != WorkingFileState.unmodified &&
        e.indexState != WorkingFileState.untracked,
  );
  bool get onDisk =>
      entries.any((e) => e.workingTreeState != WorkingFileState.unmodified);

  late final List<SheetLine> changes = [for (final b in blocks) ...b.changes];
  late final int takenLines = changes.where((l) => l.taken).length;
}

/// Puts the two diffs of a file together. That takes [areWhole] ones; otherwise
/// what is taken comes first, then the rest.
SheetFile composeFile({
  required String path,
  required List<WorkingFileEntry> entries,
  FileDiff? staged,
  FileDiff? unstaged,
  bool areWhole = false,
}) {
  final both = [?staged, ?unstaged];
  final isBinary = both.any((d) => d.isBinary);
  final whole = areWhole && staged != null && unstaged != null
      ? composeIndex(staged, unstaged)
      : null;
  final blocks = isBinary
      ? const <SheetBlock>[]
      : whole != null
      ? _blocksOf(whole)
      : [
          for (final hunk in staged?.hunks ?? const <DiffHunk>[])
            SheetBlock([
              for (final line in hunk.lines)
                SheetLine(line, taken: line.kind != DiffLineKind.context),
            ]),
          for (final hunk in unstaged?.hunks ?? const <DiffHunk>[])
            SheetBlock([
              for (final line in hunk.lines) SheetLine(line, source: line),
            ]),
        ];
  final lines = [for (final b in blocks) ...b.lines];
  final file = SheetFile(
    path: path,
    entries: entries,
    blocks: blocks,
    staged: staged,
    unstaged: unstaged,
    isBinary: isBinary,
    truncated: both.any((d) => d.truncated),
    byLine:
        entries.length == 1 &&
        !isBinary &&
        lines.isNotEmpty &&
        (staged == null || unstaged == null || whole != null) &&
        (staged == null ||
            staged.changeKind == FileChangeKind.modified ||
            staged.changeKind == FileChangeKind.added) &&
        (unstaged == null || unstaged.changeKind == FileChangeKind.modified) &&
        !lines.every((l) => l.line.content.startsWith('Subproject commit ')) &&
        !lines.any((l) => l.line.content.contains('\uFFFD')),
    note: isBinary
        ? 'Binary file (no preview)'
        : lines.isNotEmpty
        ? null
        : both.any((d) => d.changeKind == FileChangeKind.renamed)
        ? 'Moved, nothing else changed'
        : both.any((d) => d.changeKind == FileChangeKind.modified)
        ? 'Only the file mode changed'
        : 'Empty file',
  );
  return file.isConflicted
      ? SheetFile(
          path: path,
          entries: entries,
          blocks: blocks,
          note: lines.isEmpty ? 'Both sides changed this file' : null,
        )
      : file;
}

/// An untracked folder taken as one.
SheetFile untrackedFolder(WorkingFileEntry entry, int files) => SheetFile(
  path: entry.path,
  entries: [entry],
  note: files <= 1 ? 'A repository of its own' : 'A folder with $files files',
);

/// The content of an untracked file, all of it new.
SheetFile untrackedFile(WorkingFileEntry entry, Uint8List? bytes, int size) {
  SheetFile noted(String note, {bool isBinary = false}) => SheetFile(
    path: entry.path,
    entries: [entry],
    note: note,
    isBinary: isBinary,
  );
  if (bytes == null) {
    final megabytes = (size / (1024 * 1024)).toStringAsFixed(1);
    return noted(
      size == 0 ? 'Cannot be read' : 'Too large to show ($megabytes MB)',
    );
  }
  if (bytes.isEmpty) return noted('Empty file');
  // As git tells a binary file from a text.
  if (bytes.take(8000).contains(0)) {
    return noted('Binary file (no preview)', isBinary: true);
  }
  final text = utf8.decode(bytes, allowMalformed: true);
  final ended = text.endsWith('\n');
  final content = text.split('\n');
  if (ended) content.removeLast();
  return SheetFile(
    path: entry.path,
    entries: [entry],
    blocks: [
      SheetBlock([
        for (final (i, line) in content.indexed)
          SheetLine(
            DiffLine(
              kind: DiffLineKind.addition,
              newLine: i + 1,
              content: line.endsWith('\r')
                  ? line.substring(0, line.length - 1)
                  : line,
              noNewlineAtEof: !ended && i == content.length - 1,
            ),
          ),
      ]),
    ],
  );
}

/// A line of a file with where it is: in the last commit, in the index, on
/// disk. It is a change between commit and disk, taken when the index has
/// what the disk has.
final class IndexLine {
  IndexLine._(
    this.content, {
    required this.inHead,
    required this.inIndex,
    required this.onDisk,
    required this.noNewlineAtEof,
    this.source,
  });
  final String content;
  final bool inHead;
  final bool inIndex;
  final bool onDisk;
  final bool noNewlineAtEof;
  final DiffLine? source;
  late final SheetLine line;

  void _number(int head, int disk) {
    final kind = inHead && onDisk
        ? DiffLineKind.context
        : inHead
        ? DiffLineKind.deletion
        : DiffLineKind.addition;
    line = SheetLine(
      DiffLine(
        kind: kind,
        content: content,
        oldLine: inHead ? head : null,
        newLine: onDisk ? disk : null,
        noNewlineAtEof: noNewlineAtEof,
      ),
      taken: kind != DiffLineKind.context && inIndex != inHead,
      source: source,
    );
  }
}

/// Every line of a file, out of its two diffs with all the lines around the
/// changes; either is null when there is nothing to it. Null when the diffs do
/// not meet in the same index.
List<IndexLine>? composeIndex(FileDiff? staged, FileDiff? unstaged) {
  bool isWhole(FileDiff? diff) =>
      diff == null ||
      diff.hunks.length == 1 &&
          !diff.truncated &&
          diff.hunks.single.oldStart <= 1 &&
          diff.hunks.single.newStart <= 1;
  if (!isWhole(staged) || !isWhole(unstaged)) return null;
  final s = staged?.hunks.single.lines;
  final u = unstaged?.hunks.single.lines;
  final result = <IndexLine>[];
  void add(
    DiffLine line, {
    required bool head,
    required bool index,
    required bool disk,
    DiffLine? source,
  }) => result.add(
    IndexLine._(
      line.content,
      inHead: head,
      inIndex: index,
      onDisk: disk,
      noNewlineAtEof: line.noNewlineAtEof,
      source: source,
    ),
  );

  var i = 0;
  var j = 0;
  while (true) {
    while (s != null && i < s.length && s[i].kind == DiffLineKind.deletion) {
      add(s[i++], head: true, index: false, disk: false);
    }
    while (u != null && j < u.length && u[j].kind == DiffLineKind.addition) {
      add(u[j], head: false, index: false, disk: true, source: u[j]);
      j++;
    }
    final fromHead = s == null || i >= s.length ? null : s[i++];
    final toDisk = u == null || j >= u.length ? null : u[j++];
    if (fromHead == null && toDisk == null) break;
    if (s != null && u != null) {
      if (fromHead == null ||
          toDisk == null ||
          fromHead.content != toDisk.content ||
          fromHead.noNewlineAtEof != toDisk.noNewlineAtEof) {
        return null;
      }
    }
    final staysOnDisk = toDisk?.kind != DiffLineKind.deletion;
    add(
      (fromHead ?? toDisk)!,
      head: fromHead?.kind != DiffLineKind.addition,
      index: true,
      disk: staysOnDisk,
      source: staysOnDisk ? null : toDisk,
    );
  }
  var head = 0;
  var disk = 0;
  for (final line in result) {
    if (line.inHead) head++;
    if (line.onDisk) disk++;
    line._number(head, disk);
  }
  return result;
}

/// Each change with three lines before and after.
List<SheetBlock> _blocksOf(List<IndexLine> lines) {
  const around = 3;
  final blocks = <SheetBlock>[];
  int? from;
  var until = 0;
  void close() {
    if (from != null) {
      blocks.add(
        SheetBlock([
          for (final l in lines.getRange(from!, math.min(until, lines.length)))
            l.line,
        ]),
      );
    }
    from = null;
  }

  for (final (i, line) in lines.indexed) {
    if (!line.line.isChange) continue;
    if (from == null || i - around > until) {
      close();
      from = math.max(0, i - around);
    }
    until = i + 1 + around;
  }
  close();
  return blocks;
}

/// The patch that gives a file with the lines [index] in the index those of
/// [wanted] instead, or null when they are the same.
String? patchToIndex(
  String path,
  List<IndexLine> lines, {
  required Set<IndexLine> index,
  required Set<IndexLine> wanted,
}) {
  final diff = <DiffLine>[];
  var old = 0;
  var now = 0;
  for (final line in lines) {
    final had = index.contains(line);
    final has = wanted.contains(line);
    if (!had && !has) continue;
    diff.add(
      DiffLine(
        kind: !has
            ? DiffLineKind.deletion
            : had
            ? DiffLineKind.context
            : DiffLineKind.addition,
        content: line.content,
        oldLine: had ? ++old : null,
        newLine: has ? ++now : null,
        noNewlineAtEof: line.noNewlineAtEof,
      ),
    );
  }
  final changes = diff.where((l) => l.kind != DiffLineKind.context).toSet();
  if (changes.isEmpty) return null;
  return buildSelectionPatch(
    FileDiff(
      path: path,
      changeKind: FileChangeKind.modified,
      isBinary: false,
      linesAdded: 0,
      linesDeleted: 0,
      hunks: [
        DiffHunk(
          oldStart: old == 0 ? 0 : 1,
          oldCount: old,
          newStart: now == 0 ? 0 : 1,
          newCount: now,
          header: '',
          lines: diff,
        ),
      ],
    ),
    changes,
  );
}
