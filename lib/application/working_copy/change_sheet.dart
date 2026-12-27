import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/diff/file_summary.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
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

  /// The replaced lines: among changes with nothing between them and as many
  /// lines removed as added, the n-th removed one became the n-th added one.
  late final List<({SheetLine removed, SheetLine added})> replaced = [
    for (final run in lines.splitBefore((l) => !l.isChange))
      ..._replacedIn(run.where((l) => l.isChange)),
  ];

  static Iterable<({SheetLine removed, SheetLine added})> _replacedIn(
    Iterable<SheetLine> run,
  ) {
    final removed = [
      for (final l in run)
        if (l.line.kind == DiffLineKind.deletion) l,
    ];
    final added = [
      for (final l in run)
        if (l.line.kind == DiffLineKind.addition) l,
    ];
    return [
      if (removed.length == added.length)
        for (final (i, line) in removed.indexed)
          (removed: line, added: added[i]),
    ];
  }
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
  }) : isRead = true,
       counted = null;

  /// A file known by its status only. It is taken as one until its lines are
  /// read; [counted] says how many it has, when that is known.
  SheetFile.listed({required this.path, required this.entries, this.counted})
    : isRead = false,
      blocks = const [],
      staged = null,
      unstaged = null,
      byLine = false,
      isBinary = false,
      truncated = false,
      note = null;

  final String path;

  /// Whether what is in the file is here too.
  final bool isRead;
  final ChangeCount? counted;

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

  /// A file in conflict is in no commit until it is taken.
  bool get inIndex =>
      !isConflicted &&
      entries.any(
        (e) =>
            e.indexState != WorkingFileState.unmodified &&
            e.indexState != WorkingFileState.untracked,
      );
  bool get onDisk =>
      entries.any((e) => e.workingTreeState != WorkingFileState.unmodified);

  /// Whether some of its lines can be discarded or stashed.
  late final bool canPatch =
      byLine && unstaged != null && canSelectPatch(unstaged!);

  late final List<SheetLine> changes = [for (final b in blocks) ...b.changes];

  late final Map<SheetLine, List<SheetLine>> _replaced = {
    for (final block in blocks)
      for (final (:removed, :added) in block.replaced) ...{
        removed: [removed, added],
        added: [removed, added],
      },
  };

  /// [line] with the one it replaced or that replaced it, if there is one.
  List<SheetLine> whole(SheetLine line) => _replaced[line] ?? [line];

  late final int takenLines = isRead
      ? changes.where((l) => l.taken).length
      : counted?.staged ?? 0;

  /// How many lines changed, 0 when there are none or that is not known.
  late final int lineCount = isRead
      ? changes.length
      : (counted?.staged ?? 0) + (counted?.unstaged ?? 0);
}

/// The changed lines of a file in the index, and those on disk only.
typedef ChangeCount = ({int staged, int unstaged});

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
  final summary =
      both.length == 1 || both.length == 2 && fileSummary(both.first) != null
      ? fileSummary(both.last)
      : null;
  if (summary != null) {
    return SheetFile(
      path: path,
      entries: entries,
      staged: staged,
      unstaged: unstaged,
      note: summary,
    );
  }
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
  return SheetFile(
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
}

/// A file in conflict, with what the two sides did to it.
SheetFile conflictedFile(String path, List<WorkingFileEntry> entries) =>
    SheetFile(
      path: path,
      entries: entries,
      note: describeConflict(
        entries.map((e) => e.unmerged).nonNulls.firstOrNull ??
            UnmergedKind.bothModified,
        const (
          ours: ConflictSide('Your side', phrase: 'your side'),
          theirs: ConflictSide('The other side', phrase: 'the other side'),
        ),
      ),
    );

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
  if (lfsSummary(bytes) case final summary?) return noted(summary);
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
  final ordered = [
    for (final run in result.splitBetween(
      (a, b) => (a.inHead && a.onDisk) != (b.inHead && b.onDisk),
    ))
      ..._besideWhatTheyReplace(run),
  ];
  var head = 0;
  var disk = 0;
  for (final line in ordered) {
    if (line.inHead) head++;
    if (line.onDisk) disk++;
    line._number(head, disk);
  }
  return ordered;
}

/// Git lists the lines removed before the ones added. Each added line comes
/// right after the one it replaced instead, so that in an index with only some
/// of them each is in its place, unless the index has them in another order.
List<IndexLine> _besideWhatTheyReplace(List<IndexLine> run) {
  final removed = run.where((line) => line.inHead).toList();
  final added = run.where((line) => !line.inHead).toList();
  if (removed.length != added.length) return run;
  final beside = [
    for (final (i, line) in removed.indexed) ...[line, added[i]],
  ];
  Iterable<IndexLine> inIndex(List<IndexLine> lines) =>
      lines.where((line) => line.inIndex);
  return const IterableEquality<IndexLine>(
        IdentityEquality(),
      ).equals(inIndex(run), inIndex(beside))
      ? beside
      : run;
}

/// The whole [unstaged] diff with each added line right after the one it
/// replaced, so that a patch with only some of them leaves the others in their
/// place. Null when [staged] is of another index.
FileDiff? besideWhatIsReplaced(FileDiff? staged, FileDiff unstaged) {
  final lines = composeIndex(staged, unstaged);
  if (lines == null) return null;
  final hunk = unstaged.hunks.single;
  return FileDiff(
    path: unstaged.path,
    changeKind: unstaged.changeKind,
    isBinary: unstaged.isBinary,
    linesAdded: unstaged.linesAdded,
    linesDeleted: unstaged.linesDeleted,
    hunks: [
      DiffHunk(
        oldStart: hunk.oldStart,
        oldCount: hunk.oldCount,
        newStart: hunk.newStart,
        newCount: hunk.newCount,
        header: hunk.header,
        lines: [
          for (final line in lines)
            if (line.inIndex || line.onDisk)
              line.source ??
                  DiffLine(
                    kind: DiffLineKind.context,
                    content: line.content,
                    noNewlineAtEof: line.noNewlineAtEof,
                  ),
        ],
      ),
    ],
  );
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
