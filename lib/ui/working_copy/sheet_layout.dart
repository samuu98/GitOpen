import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/files/path_tree.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/diff_strips.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/working_copy/sheet_place.dart';

/// A file or a folder of the sheet as it is drawn.
class SheetItem implements Placed {
  SheetItem(this.path, this.name, this.depth, {this.file, this.closed = false});
  @override
  final String path;
  final String name;
  final int depth;

  /// Null for a folder.
  final SheetFile? file;
  final bool closed;

  @override
  double top = 0;
  @override
  double height = 0;
  List<double> blocks = const [];

  @override
  bool get isComing => !closed && !(file?.isRead ?? true);
}

/// What the keys can be on: the header of an item, or one of its lines.
typedef SheetStop = ({SheetItem item, SheetBlock? block, SheetLine? line});

/// Whether [file] shows something that is not made of lines.
bool hasTail(SheetFile file) =>
    file.truncated ||
    file.note != null ||
    (file.isBinary && isImagePath(file.path));

/// Where everything in the sheet stands. All heights are known before anything
/// is built, but for the files that are not read yet: these have the height
/// they had when they were last read, or that of a few lines.
class SheetLayout {
  SheetLayout(this._place);

  final SheetPlace _place;
  final Set<DiffLine> _inFull = Set.identity();
  Expando<DiffRows> _rows = Expando();
  Expando<int> _counts = Expando();
  final Expando<Map<DiffLine, int>> _rowsByLine = Expando();
  bool _split = false;
  bool _wordDiff = false;

  List<SheetItem> items = const [];

  /// Another one means that the same file is drawn in another way.
  int revision = 0;

  // Heights in the current theme and text scale.
  double line = 0;
  double header = 0;
  double blockHeader = 0;
  double folder = 0;
  static const underLines = 10.0;

  /// Lines a file is taken to have before anything is known of them.
  static const _linesAhead = 5;

  /// The line under the header is part of it.
  double get _body => header + 1;

  void update(
    BuildContext context,
    List<SheetFile> files, {
    required bool split,
    required bool wordDiff,
    required bool asTree,
    required bool searching,
  }) {
    if (split != _split || wordDiff != _wordDiff) {
      _split = split;
      _wordDiff = wordDiff;
      _rows = Expando();
      _counts = Expando();
      revision++;
    }
    final typography = AppTypography.of(context);
    double tall(TextStyle style, double around, double least) =>
        math.max(least, DiffMetrics.heightOf(context, style) + around);
    final before = (line, header, blockHeader, folder);
    line = DiffMetrics.of(context).lineHeight;
    header = tall(typography.bodyStrong, 16, 38);
    blockHeader = tall(typography.meta, 6, 24);
    folder = tall(typography.body, 8, 28);
    if (before != (line, header, blockHeader, folder)) revision++;

    items = asTree
        ? _treeItems(files, searching: searching)
        : [
            for (final file in files)
              SheetItem(
                file.path,
                file.path,
                0,
                file: file,
                closed: _place.closed.contains(file.path),
              ),
          ];
    var at = 0.0;
    for (final item in items) {
      item
        ..top = at
        ..height = _heightOf(item);
      at += item.height;
    }
  }

  List<SheetItem> _treeItems(List<SheetFile> files, {required bool searching}) {
    final items = <SheetItem>[];
    void visit(List<PathTreeNode<SheetFile>> nodes, int depth) {
      for (final node in nodes) {
        if (node.item case final file?) {
          items.add(
            SheetItem(
              file.path,
              node.name,
              depth,
              file: file,
              closed: _place.closed.contains(file.path),
            ),
          );
          continue;
        }
        final path = '${node.path}/';
        // A search opens the folders of what it finds.
        final closed = !searching && _place.closedFolders.contains(path);
        items.add(SheetItem(path, node.name, depth, closed: closed));
        if (!closed) visit(node.children, depth + 1);
      }
    }

    visit(
      buildFileTree(
        files,
        (file) => file.path.endsWith('/')
            ? file.path.substring(0, file.path.length - 1)
            : file.path,
      ),
      0,
    );
    return items;
  }

  double _heightOf(SheetItem item) {
    final file = item.file;
    if (file == null) return folder;
    if (item.closed) return _body;
    if (!file.isRead) {
      return _place.heights[item.path] ??
          _body + blockHeader + _linesAhead * line + underLines;
    }
    item.blocks = [
      for (final block in file.blocks)
        blockHeader + _countOf(block) * line + underLines,
    ];
    return _place.heights[item.path] =
        _body +
        item.blocks.fold(0, (sum, height) => sum + height) +
        (hasTail(file) ? (_place.tails[item.path] ?? 40) + underLines : 0);
  }

  // Rows ---------------------------------------------------------------------

  DiffRows rowsOf(SheetBlock block) => _rows[block] ??= DiffRows(
    block.diffLines,
    split: _split,
    wordDiff: _wordDiff,
    inFull: _inFull,
  );

  /// The rows themselves are worked out for the blocks on screen only.
  int _countOf(SheetBlock block) => _counts[block] ??=
      !_split && block.lines.every((l) => l.line.content.length <= longDiffLine)
      ? block.lines.length
      : rowsOf(block).rows.length;

  /// The first row of each line.
  Map<DiffLine, int> _rowsByLineOf(SheetBlock block) {
    final rows = rowsOf(block);
    return _rowsByLine[rows] ??= Map.identity()
      ..addEntries([
        for (final (i, row) in rows.rows.indexed.toList().reversed)
          for (final piece in [?row.left, ?row.right]) MapEntry(piece.line, i),
      ]);
  }

  void showInFull(SheetBlock block, List<DiffLine> lines) {
    _inFull.addAll(lines);
    _rows[block] = null;
    _counts[block] = null;
    revision++;
  }

  /// The rows of every open file, as they are selected and copied.
  Iterable<(DiffRowsKey, List<DiffPiece>)> openRows() sync* {
    for (final (i, item) in items.indexed) {
      if (item.closed) continue;
      for (final (j, block) in (item.file?.blocks ?? const []).indexed) {
        yield* DiffStrips.groupsOf(rowsOf(block), (i, j));
      }
    }
  }

  // Places -------------------------------------------------------------------

  /// Where to open the sheet.
  double get openAt {
    final top = _place.top;
    final item = items.where((item) => item.path == top?.path).firstOrNull;
    return item == null ? _place.offset : item.top + top!.out;
  }

  /// Remembers that the sheet is [pixels] down.
  void keepPlace(double pixels) {
    _place
      ..offset = pixels
      ..top = null;
    if (items.isEmpty) return;
    final item = items[placedAt(items, pixels)];
    _place.top = (path: item.path, out: pixels - item.top);
  }

  /// The files whose lines are to be there when the screen shows what is
  /// between [start] and [end]: those in sight first, then those after and
  /// before them for three screens.
  List<String> near(double start, double end) {
    if (items.isEmpty) return const [];
    final far = 3 * (end - start);
    final first = placedAt(items, start);
    final before = placedAt(items, start - far);
    final after = placedAt(items, end + far);
    return [
      for (final i in [
        for (var i = first; i <= after; i++) i,
        for (var i = first - 1; i >= before; i--) i,
      ])
        if (items[i] case SheetItem(file: _?, closed: false, :final path)) path,
    ];
  }

  /// Whether some lines are missing less than a screen away.
  bool isMissing(double start, double end) {
    if (items.isEmpty) return false;
    final screen = end - start;
    return items
        .getRange(
          placedAt(items, start - screen),
          placedAt(items, end + screen) + 1,
        )
        .any((item) => item.isComing);
  }

  // Stops --------------------------------------------------------------------

  Iterable<SheetStop> stopsOf(SheetItem item) sync* {
    yield (item: item, block: null, line: null);
    if (item.closed) return;
    for (final block in item.file?.blocks ?? const <SheetBlock>[]) {
      for (final line in block.changes) {
        yield (item: item, block: block, line: line);
      }
    }
  }

  /// Where the keys are, or the first row when that is gone.
  SheetStop? get cursor {
    if (items.isEmpty) return null;
    final cursor = _place.cursor;
    final item = items.where((i) => i.path == cursor?.path).firstOrNull;
    if (item == null) return stopsOf(items.first).first;
    final stops = stopsOf(item);
    return stops.firstWhere(
      (stop) => stop.line?.line == cursor?.line,
      orElse: () => stops.first,
    );
  }

  /// The stop before or after [from], over the ends of the files.
  SheetStop next(SheetStop from, {required bool down}) {
    final stops = stopsOf(from.item).toList();
    final at =
        stops.indexWhere((stop) => stop.line == from.line) + (down ? 1 : -1);
    if (at >= 0 && at < stops.length) return stops[at];
    final item = items.indexOf(from.item) + (down ? 1 : -1);
    if (item < 0 || item >= items.length) return from;
    return down ? stopsOf(items[item]).first : stopsOf(items[item]).last;
  }

  /// The stop nearest to [offset].
  SheetStop nearest(double offset) {
    double far(SheetStop stop) => (topOf(stop) - offset).abs();
    return stopsOf(
      items[placedAt(items, offset)],
    ).reduce((best, stop) => far(stop) < far(best) ? stop : best);
  }

  /// From the start of the scroll view.
  double topOf(SheetStop stop) {
    final (:item, :block, :line) = stop;
    if (block == null) return item.top;
    final index = item.file!.blocks.indexOf(block);
    var top = item.top + _body;
    for (var i = 0; i < index; i++) {
      top += item.blocks[i];
    }
    if (line == null) return top;
    final row = _rowsByLineOf(block)[line.line] ?? 0;
    return top + blockHeader + row * this.line;
  }

  double heightOf(SheetStop stop) => stop.block == null
      ? stop.item.file == null
            ? folder
            : header
      : stop.line == null
      ? blockHeader
      : line;
}
