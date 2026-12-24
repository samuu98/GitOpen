import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/files/path_tree.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/expanding_search.dart';
import 'package:gitopen/ui/common/file_list_mode_toggle.dart';
import 'package:gitopen/ui/common/image_diff_view.dart';
import 'package:gitopen/ui/common/measured_height.dart';
import 'package:gitopen/ui/common/truncated_diff_banner.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/discard_changes.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// Where someone was in the sheet of a repository, for when they come back.
class SheetPlace {
  double offset = 0;

  /// What the keys act on: a line, or the header of the file or folder.
  ({String path, DiffLine? line})? cursor;
  final Set<String> closed = {};
  final Set<String> closedFolders = {};

  /// Heights of what is not made of lines, once shown.
  final Map<String, double> tails = {};
}

final sheetPlaceProvider = Provider.family<SheetPlace, RepoLocation>(
  (_, _) => SheetPlace(),
);

/// Lines that were just taken, with the place of those on screen.
typedef TakenRows = ({
  SheetFile file,
  List<SheetLine> lines,
  List<({SheetLine? line, Rect rect})> rows,
});

/// A file or a folder of the sheet as it is drawn.
class _Item {
  _Item(this.path, this.name, this.depth, {this.file, this.closed = false});
  final String path;
  final String name;
  final int depth;

  /// Null for a folder.
  final SheetFile? file;
  final bool closed;

  double top = 0;
  double height = 0;
  List<double> blocks = const [];
  Widget? tail;
}

typedef _Stop = ({_Item item, SheetBlock? block, SheetLine? line});

/// Every changed file, one under the other, with its changed lines.
class ChangesSheet extends ConsumerStatefulWidget {
  const ChangesSheet({
    required this.repo,
    required this.files,
    this.onTaken,
    super.key,
  });
  final RepoLocation repo;
  final List<SheetFile> files;
  final ValueChanged<TakenRows>? onTaken;

  @override
  ConsumerState<ChangesSheet> createState() => _ChangesSheetState();
}

class _ChangesSheetState extends ConsumerState<ChangesSheet> {
  late final SheetPlace _place = ref.read(sheetPlaceProvider(widget.repo));
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: _place.offset,
  )..addListener(() => _place.offset = _scroll.offset);
  late final DiffSelection _selection = DiffSelection(_openRows);
  late final FileRowActions _actions = FileRowActions(ref);
  final FocusNode _focus = FocusNode(debugLabel: 'changes');
  final FocusNode _lens = FocusNode(debugLabel: 'filter changes');
  final TextEditingController _filter = TextEditingController();
  final GlobalKey _viewport = GlobalKey();

  /// Lines chosen to go together, all of one file.
  ({String path, Set<DiffLine> lines})? _marked;
  final Set<DiffLine> _inFull = Set.identity();

  List<_Item> _items = const [];
  Map<SheetBlock, DiffRows> _rows = Map.identity();
  Map<SheetBlock, int> _counts = Map.identity();
  List<SheetFile>? _countedFor;
  DiffViewMode? _mode;
  bool? _wordDiff;
  bool _acting = false;

  // Heights in the current theme and text scale.
  double _line = 0;
  double _header = 0;
  double _blockHeader = 0;
  double _folder = 0;
  static const _underLines = 10.0;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_redraw);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tellSelected();
      FocusScope.of(context).autofocus(_focus);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _selection.dispose();
    _focus.dispose();
    _lens.dispose();
    _filter.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  StagingState get _staging => ref.read(stagingProvider(widget.repo));
  Staging get _queue => ref.read(stagingProvider(widget.repo).notifier);

  /// The file the rest of the app acts on, as the stash menu does.
  void _tellSelected() {
    final path = _place.cursor?.path;
    ref
        .read(selectedFileProvider.notifier)
        .state = path == null || !widget.files.any((f) => f.path == path)
        ? null
        : (path: path, staged: false);
  }

  void _moveCursor(_Stop stop, {bool reveal = false}) {
    _place.cursor = (path: stop.item.path, line: stop.line?.line);
    _tellSelected();
    setState(() {});
    if (reveal) _reveal(stop);
  }

  // Layout -----------------------------------------------------------------

  DiffRows _rowsOf(SheetBlock block) => _rows[block] ??= DiffRows(
    block.diffLines,
    split: _mode == DiffViewMode.sideBySide,
    wordDiff: _wordDiff ?? false,
    inFull: _inFull,
  );

  /// The rows themselves are worked out for the blocks on screen only.
  int _countOf(SheetBlock block) => _counts[block] ??=
      _mode == DiffViewMode.unified &&
          block.lines.every((l) => l.line.content.length <= longDiffLine)
      ? block.lines.length
      : _rowsOf(block).rows.length;

  void _layOut(BuildContext context) {
    final mode = ref.watch(diffViewModeProvider);
    final wordDiff = ref.watch(wordDiffEnabledProvider);
    if (!identical(widget.files, _countedFor) ||
        mode != _mode ||
        wordDiff != _wordDiff) {
      _countedFor = widget.files;
      _mode = mode;
      _wordDiff = wordDiff;
      _rows = Map.identity();
      _counts = Map.identity();
    }
    final typography = AppTypography.of(context);
    double tall(TextStyle style, double around, double least) =>
        math.max(least, DiffMetrics.heightOf(context, style) + around);
    _line = DiffMetrics.of(context).lineHeight;
    _header = tall(typography.bodyStrong, 16, 38);
    _blockHeader = tall(typography.meta, 6, 24);
    _folder = tall(typography.body, 8, 28);

    final asTree = ref.watch(
      appSettingsProvider.select((s) => s.fileListsAsTree),
    );
    _items = asTree ? _treeItems() : _listItems();
    var at = 0.0;
    for (final item in _items) {
      item
        ..top = at
        ..height = _measure(context, item);
      at += item.height;
    }
  }

  List<SheetFile> get _shown {
    final words = _filter.text.trim().toLowerCase();
    if (words.isEmpty) return widget.files;
    return [
      for (final file in widget.files)
        if (file.path.toLowerCase().contains(words) ||
            (file.oldPath?.toLowerCase().contains(words) ?? false))
          file,
    ];
  }

  List<_Item> _listItems() => [
    for (final file in _shown)
      _Item(
        file.path,
        file.path,
        0,
        file: file,
        closed: _place.closed.contains(file.path),
      ),
  ];

  List<_Item> _treeItems() {
    final items = <_Item>[];
    void visit(List<PathTreeNode<SheetFile>> nodes, int depth) {
      for (final node in nodes) {
        if (node.item case final file?) {
          items.add(
            _Item(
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
        final closed =
            _filter.text.isEmpty && _place.closedFolders.contains(path);
        items.add(_Item(path, node.name, depth, closed: closed));
        if (!closed) visit(node.children, depth + 1);
      }
    }

    visit(
      buildFileTree(
        _shown,
        (file) => file.path.endsWith('/')
            ? file.path.substring(0, file.path.length - 1)
            : file.path,
      ),
      0,
    );
    return items;
  }

  double _measure(BuildContext context, _Item item) {
    final file = item.file;
    if (file == null) return _folder;
    // The line under the header is part of it.
    if (item.closed) return _header + 1;
    item
      ..blocks = [
        for (final block in file.blocks)
          _blockHeader + _countOf(block) * _line + _underLines,
      ]
      ..tail = _tail(context, file);
    return _header +
        1 +
        item.blocks.fold(0, (sum, height) => sum + height) +
        (item.tail == null ? 0 : (_place.tails[item.path] ?? 40) + _underLines);
  }

  /// What a file shows besides its lines, if anything.
  Widget? _tail(BuildContext context, SheetFile file) {
    if (file.isBinary && isImagePath(file.path)) {
      return ImageDiffView(
        repo: widget.repo,
        oldPath: file.oldPath ?? file.path,
        newPath: file.path,
        oldRevision: const FileRevisionHead(),
        newRevision: file.onDisk
            ? const FileRevisionWorkingTree()
            : const FileRevisionIndex(),
      );
    }
    if (file.truncated) {
      return TruncatedDiffBanner(
        onLoadFull: () => ref
            .read(shownInFullProvider(widget.repo).notifier)
            .update((paths) => {...paths, file.path}),
      );
    }
    if (file.note case final note?) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(40, 10, 12, 0),
        child: Text(
          note,
          style: AppTypography.of(
            context,
          ).body.copyWith(color: AppPalette.of(context).fg2),
        ),
      );
    }
    return null;
  }

  Iterable<(DiffRowsKey, List<DiffPiece>)> _openRows() sync* {
    for (final (i, item) in _items.indexed) {
      if (item.closed) continue;
      for (final (j, block) in (item.file?.blocks ?? const []).indexed) {
        yield* diffRowGroups(_rowsOf(block), (i, j));
      }
    }
  }

  // Keys -------------------------------------------------------------------

  Iterable<_Stop> _stopsOf(_Item item) sync* {
    yield (item: item, block: null, line: null);
    if (item.closed) return;
    for (final block in item.file?.blocks ?? const <SheetBlock>[]) {
      for (final line in block.changes) {
        yield (item: item, block: block, line: line);
      }
    }
  }

  /// Where the keys are, or the first row when that is gone.
  _Stop? get _cursor {
    if (_items.isEmpty) return null;
    final cursor = _place.cursor;
    final item = _items.where((i) => i.path == cursor?.path).firstOrNull;
    if (item == null) return _stopsOf(_items.first).first;
    final stops = _stopsOf(item);
    return stops.firstWhere(
      (stop) => stop.line?.line == cursor?.line,
      orElse: () => stops.first,
    );
  }

  /// The stop [steps] after the cursor, over the ends of the files.
  _Stop? _stopAt(int steps) {
    final from = _cursor;
    if (from == null) return null;
    var item = _items.indexOf(from.item);
    var stops = _stopsOf(from.item).toList();
    var at = stops.indexWhere((stop) => stop.line == from.line) + steps;
    while (at < 0 && item > 0) {
      stops = _stopsOf(_items[--item]).toList();
      at += stops.length;
    }
    while (at >= stops.length && item < _items.length - 1) {
      at -= stops.length;
      stops = _stopsOf(_items[++item]).toList();
    }
    return stops[at.clamp(0, stops.length - 1)];
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_focus.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final cursor = _cursor;
    if (cursor == null) return KeyEventResult.ignored;
    final shift = keys.isShiftPressed;
    void go(_Stop? stop) {
      if (stop == null) return;
      if (shift) {
        _mark(cursor, on: true);
        _mark(stop, on: true);
      } else {
        _marked = null;
      }
      _moveCursor(stop, reveal: true);
    }

    final page = _line == 0 || !_scroll.hasClients
        ? 10
        : math.max(1, _scroll.position.viewportDimension ~/ _line - 2);
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        go(_stopAt(1));
      case LogicalKeyboardKey.arrowUp:
        go(_stopAt(-1));
      case LogicalKeyboardKey.pageDown:
        go(_stopAt(page));
      case LogicalKeyboardKey.pageUp:
        go(_stopAt(-page));
      case LogicalKeyboardKey.home:
        go(_stopsOf(_items.first).first);
      case LogicalKeyboardKey.end:
        go(_stopsOf(_items.last).last);
      case LogicalKeyboardKey.arrowLeft:
        if (cursor.line == null) {
          _setOpen(cursor.item, open: false);
        } else {
          go(_stopsOf(cursor.item).first);
        }
      case LogicalKeyboardKey.arrowRight:
        _setOpen(cursor.item, open: true);
      case LogicalKeyboardKey.enter when cursor.line == null:
        _setOpen(cursor.item, open: cursor.item.closed);
      case LogicalKeyboardKey.space when event is KeyRepeatEvent:
        break;
      case LogicalKeyboardKey.space when shift && cursor.block != null:
        _toggleBlock(cursor.item, cursor.block!);
      case LogicalKeyboardKey.space:
        _toggle(cursor);
      case LogicalKeyboardKey.escape when _marked != null:
        setState(() => _marked = null);
      case LogicalKeyboardKey.contextMenu:
      case LogicalKeyboardKey.f10 when shift:
        final rect = _rectOf(cursor);
        final box = context.findRenderObject()! as RenderBox;
        final at = box.localToGlobal(rect.bottomLeft + const Offset(48, 0));
        unawaited(_menu(cursor, at));
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// From the start of the scroll view.
  double _topOf(_Stop stop) {
    final (:item, :block, :line) = stop;
    if (block == null) return item.top;
    final index = item.file!.blocks.indexOf(block);
    var top = item.top + _header + 1;
    for (var i = 0; i < index; i++) {
      top += item.blocks[i];
    }
    if (line == null) return top;
    final row = _rowsOf(block).rows.indexWhere(
      (row) =>
          identical(row.left?.line, line.line) ||
          identical(row.right?.line, line.line),
    );
    return top + _blockHeader + math.max(0, row) * _line;
  }

  void _reveal(_Stop stop) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final top = _topOf(stop);
    final bottom = top + (stop.line == null ? _header : _line);
    // A little of what comes next stays in sight.
    final margin = math.min(3 * _line, position.viewportDimension / 4);
    if (top - margin < position.pixels) {
      _scroll.jumpTo(math.max(0, top - margin));
    } else if (bottom + margin > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(
        math.min(
          position.maxScrollExtent,
          bottom + margin - position.viewportDimension,
        ),
      );
    }
  }

  /// In the coordinates of this widget.
  Rect _rectOf(_Stop stop) {
    final view = _viewport.currentContext!.findRenderObject()! as RenderBox;
    final corner = view.localToGlobal(
      Offset.zero,
      ancestor: context.findRenderObject(),
    );
    return Rect.fromLTWH(
      corner.dx,
      corner.dy + _topOf(stop) - _scroll.offset,
      view.size.width,
      stop.block == null
          ? _header
          : stop.line == null
          ? _blockHeader
          : _line,
    );
  }

  // Taking -----------------------------------------------------------------

  void _setOpen(_Item item, {required bool open}) {
    final closed = item.file == null ? _place.closedFolders : _place.closed;
    setState(() => open ? closed.remove(item.path) : closed.add(item.path));
  }

  void _mark(_Stop stop, {bool? on}) {
    final line = stop.line?.line;
    if (line == null || !stop.item.file!.byLine) return;
    final path = stop.item.path;
    final lines = _marked?.path == path ? {..._marked!.lines} : <DiffLine>{};
    on ?? !lines.contains(line) ? lines.add(line) : lines.remove(line);
    _marked = lines.isEmpty ? null : (path: path, lines: lines);
  }

  List<SheetLine> _markedLines(SheetFile file) => _marked?.path != file.path
      ? const []
      : [
          for (final line in file.changes)
            if (_marked!.lines.contains(line.line)) line,
        ];

  void _onLine(_Stop stop) {
    _focus.requestFocus();
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed) {
      _mark(stop);
      return _moveCursor(stop);
    }
    if (keys.isShiftPressed) {
      final from = _cursor;
      if (from?.line != null && from!.item == stop.item) {
        final lines = stop.item.file!.changes;
        final a = lines.indexOf(from.line!);
        final b = lines.indexOf(stop.line!);
        for (final line in lines.getRange(math.min(a, b), math.max(a, b) + 1)) {
          _mark((item: stop.item, block: null, line: line), on: true);
        }
      } else {
        _mark(stop, on: true);
      }
      return _moveCursor(stop);
    }
    _moveCursor(stop);
    _toggle(stop);
  }

  void _toggle(_Stop stop) {
    final file = stop.item.file;
    if (file == null) return _setOpen(stop.item, open: stop.item.closed);
    final line = stop.line;
    if (line == null || !file.byLine) return _toggleFiles([file]);
    final marked = _markedLines(file);
    final lines = marked.contains(line) ? marked : [line];
    final take = !_staging.isTaken(file, line);
    setState(() => _marked = null);
    _take(stop.item, lines, take: take);
  }

  void _toggleBlock(_Item item, SheetBlock block) {
    final file = item.file!;
    if (!file.byLine) return _toggleFiles([file]);
    final lines = block.changes.toList();
    _take(
      item,
      lines,
      take: lines.any((line) => !_staging.isTaken(file, line)),
    );
  }

  void _take(_Item item, List<SheetLine> lines, {required bool take}) {
    final file = item.file!;
    final moved = {
      for (final line in lines)
        if (!_staging.isTaken(file, line)) line,
    };
    _queue.takeLines(file, lines, take: take);
    // Nothing flies while a commit is being made and takes no more.
    if (take && moved.any((line) => _staging.isTaken(file, line))) {
      _tellTaken(item, moved);
    }
  }

  void _toggleFiles(List<SheetFile> files) {
    final take = files.any((file) => _staging.takes(file) != true);
    _queue.takeFiles(files, take: take);
    if (take && files.length == 1 && _staging.takes(files.single) == true) {
      final file = files.single;
      final item = _items.where((i) => i.file == file).firstOrNull;
      if (item != null) {
        widget.onTaken?.call((
          file: file,
          lines: file.changes,
          rows: _inView([(item: item, block: null, line: null)]),
        ));
      }
    }
  }

  void _tellTaken(_Item item, Set<SheetLine> lines) {
    if (widget.onTaken == null || !_scroll.hasClients) return;
    final stops = _stopsOf(item).where((stop) => lines.contains(stop.line));
    widget.onTaken!((
      file: item.file!,
      lines: lines.toList(),
      rows: _inView(stops.take(200)),
    ));
  }

  List<({SheetLine? line, Rect rect})> _inView(Iterable<_Stop> stops) {
    final box = context.findRenderObject()! as RenderBox;
    final view = Offset.zero & box.size;
    return [
      for (final stop in stops)
        if (_rectOf(stop) case final rect when view.contains(rect.center))
          (line: stop.line, rect: box.localToGlobal(rect.topLeft) & rect.size),
    ];
  }

  // Menus and dangerous actions ---------------------------------------------

  /// The lines of [file] on disk that are not in the next commit, which is
  /// what a stash or a discard works on.
  Set<DiffLine> _onlyOnDisk(SheetFile file, Iterable<SheetLine> lines) => {
    if (file.byLine && file.unstaged != null)
      for (final line in lines)
        if (!_staging.isTaken(file, line)) ?line.source,
  };

  /// Runs [action] once git has all that was taken so far.
  Future<void> _act(
    SheetFile file,
    Future<void> Function(SheetFile file) action,
  ) async {
    if (_acting) return;
    _acting = true;
    try {
      await _queue.settled;
      if (!mounted) return;
      final files = ref.read(changesProvider(widget.repo)).value;
      final now = files?.where((f) => f.path == file.path).firstOrNull;
      if (now != null) await action(now);
    } finally {
      _acting = false;
    }
  }

  Future<void> _patch(
    SheetFile file,
    Iterable<SheetLine> lines,
    PatchAction action, {
    required bool block,
  }) {
    final chosen = {for (final line in lines) line.line};
    return _act(file, (now) async {
      final selected = _onlyOnDisk(
        now,
        now.changes.where((line) => chosen.contains(line.line)),
      );
      setState(() => _marked = null);
      await _actions.applySelection(
        context,
        widget.repo,
        now.unstaged!,
        selected,
        action,
        what: block ? 'block' : (selected.length == 1 ? 'line' : 'lines'),
      );
    });
  }

  Future<void> _stashFile(SheetFile file) => _act(
    file,
    (now) => _actions.stash(context, widget.repo, now.entries.last),
  );

  Future<void> _discardFile(SheetFile file) => _act(
    file,
    (now) => _actions.discardFile(context, widget.repo, now.entries.last),
  );

  Future<void> _discardAll() async {
    if (_acting) return;
    _acting = true;
    try {
      await _queue.settled;
      if (!mounted) return;
      await confirmAndDiscardAll(context, ref, widget.repo, [
        for (final file in widget.files)
          for (final entry in file.entries)
            if (entry.workingTreeState != WorkingFileState.unmodified) entry,
      ]);
    } finally {
      _acting = false;
    }
  }

  Future<void> _menu(_Stop stop, Offset at) async {
    final file = stop.item.file;
    if (file == null) return;
    _moveCursor(stop);
    final block = stop.block;
    final line = stop.line;
    if (block == null || !file.byLine) return _fileMenu(file, at);
    final marked = _markedLines(file);
    final lines = line == null
        ? block.changes.toList()
        : marked.contains(line)
        ? marked
        : [line];
    final all = block.changes.toList();
    final what = line == null
        ? 'block'
        : lines.length == 1
        ? 'line'
        : '${lines.length} lines';
    final taken = lines.every((l) => _staging.isTaken(file, l));
    final blockTaken = all.every((l) => _staging.isTaken(file, l));
    final canPatch =
        _onlyOnDisk(file, lines).isNotEmpty && canSelectPatch(file.unstaged!);
    final chosen = await AppContextMenu.show<String>(
      context,
      globalPosition: at,
      entries: [
        AppMenuItem(
          value: 'take',
          label: taken ? 'Bring back $what' : 'Take $what',
          icon: taken ? Icons.undo : Icons.add,
        ),
        if (line != null)
          AppMenuItem(
            value: 'block',
            label: blockTaken ? 'Bring back block' : 'Take block',
            icon: blockTaken ? Icons.undo : Icons.playlist_add,
          ),
        AppMenuItem(value: 'copy', label: 'Copy $what', icon: Icons.copy),
        if (canPatch) ...[
          const AppMenuDivider<String>(),
          AppMenuItem(
            value: 'stash',
            label: 'Stash $what',
            icon: Icons.inventory_outlined,
          ),
          AppMenuItem(
            value: 'discard',
            label: 'Discard $what',
            icon: Icons.delete_outline,
            danger: true,
          ),
        ],
      ],
    );
    if (!mounted) return;
    switch (chosen) {
      case 'take':
        setState(() => _marked = null);
        _take(stop.item, lines, take: !taken);
      case 'block':
        _toggleBlock(stop.item, block);
      case 'copy':
        await Clipboard.setData(
          ClipboardData(text: lines.map((l) => l.line.content).join('\n')),
        );
      case 'stash':
        await _patch(file, lines, PatchAction.stash, block: line == null);
      case 'discard':
        await _patch(file, lines, PatchAction.discard, block: line == null);
    }
  }

  Future<void> _fileMenu(SheetFile file, Offset at) async {
    final takes = _staging.takes(file);
    final chosen = await AppContextMenu.show<String>(
      context,
      globalPosition: at,
      entries: [
        if (takes != true)
          const AppMenuItem(
            value: 'take',
            label: 'Take file',
            icon: Icons.add_circle_outline,
          ),
        if (takes != false)
          const AppMenuItem(
            value: 'back',
            label: 'Bring back file',
            icon: Icons.remove_circle_outline,
          ),
        const AppMenuDivider<String>(),
        const AppMenuItem(
          value: 'stash',
          label: 'Stash file…',
          icon: Icons.inventory_outlined,
        ),
        if (file.onDisk) ...[
          const AppMenuDivider<String>(),
          AppMenuItem(
            value: 'discard',
            label: file.isUntracked ? 'Delete file' : 'Discard changes',
            icon: Icons.delete_outline,
            danger: true,
          ),
        ],
      ],
    );
    if (!mounted) return;
    switch (chosen) {
      case 'take':
        _queue.takeFiles([file], take: true);
      case 'back':
        _queue.takeFiles([file], take: false);
      case 'stash':
        await _stashFile(file);
      case 'discard':
        await _discardFile(file);
    }
  }

  Future<void> _sheetMenu(BuildContext anchor, {required bool tight}) async {
    final shown = _shown;
    final settings = ref.read(appSettingsProvider);
    final chosen = await AppContextMenu.showFor<String>(
      anchor,
      entries: [
        AppMenuItem(
          value: 'back',
          label: 'Bring all back',
          icon: Icons.undo,
          enabled: shown.any((f) => _staging.takes(f) != false),
        ),
        if (tight) ...[
          const AppMenuDivider<String>(),
          AppMenuItem(
            value: 'words',
            label: 'Mark changed words',
            icon: Icons.text_fields,
            selected: _wordDiff ?? false,
          ),
          AppMenuItem(
            value: 'split',
            label: 'Side by side',
            icon: Icons.vertical_split,
            selected: _mode == DiffViewMode.sideBySide,
          ),
          AppMenuItem(
            value: 'tree',
            label: 'Files in their folders',
            icon: Icons.account_tree_outlined,
            selected: settings.fileListsAsTree,
          ),
        ],
        const AppMenuDivider<String>(),
        const AppMenuItem(
          value: 'close',
          label: 'Close all files',
          icon: Icons.unfold_less,
        ),
        const AppMenuItem(
          value: 'open',
          label: 'Open all files',
          icon: Icons.unfold_more,
        ),
        const AppMenuDivider<String>(),
        AppMenuItem(
          value: 'discard',
          label: 'Discard all…',
          icon: Icons.delete_outline,
          danger: true,
          enabled: widget.files.any((f) => f.onDisk),
        ),
      ],
    );
    if (!mounted) return;
    switch (chosen) {
      case 'back':
        _queue.takeFiles(shown, take: false);
      case 'words':
        ref.read(wordDiffEnabledProvider.notifier).update((on) => !on);
      case 'split':
        ref
            .read(diffViewModeProvider.notifier)
            .state = _mode == DiffViewMode.sideBySide
            ? DiffViewMode.unified
            : DiffViewMode.sideBySide;
      case 'tree':
        await ref
            .read(appSettingsProvider.notifier)
            .setFileListsAsTree(!settings.fileListsAsTree);
      case 'close':
        setState(() => _place.closed.addAll(shown.map((f) => f.path)));
      case 'open':
        setState(_place.closed.clear);
      case 'discard':
        await _discardAll();
    }
  }

  // Drawing ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final staging = ref.watch(stagingProvider(widget.repo));
    _layOut(context);
    final cursor = _focus.hasFocus ? _cursor : null;
    return ExpandingSearch(
      title:
          '${widget.files.length} '
          '${widget.files.length == 1 ? 'file' : 'files'} changed',
      hint: 'Filter changed files',
      controller: _filter,
      lensFocus: _lens,
      onChanged: (_) => setState(() {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }),
      onSubmitted: _focus.requestFocus,
      builder: (context, search) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => _toolbar(
              search,
              staging,
              tight:
                  constraints.maxWidth <
                  MediaQuery.textScalerOf(context).scale(440),
            ),
          ),
          SizedBox(
            height: 1,
            child: ColoredBox(color: AppPalette.of(context).border),
          ),
          Expanded(
            key: _viewport,
            child: _items.isEmpty
                ? AppEmptyState(
                    icon: Icons.search,
                    title: 'No file has "${_filter.text.trim()}" in its name',
                  )
                : _list(staging, cursor),
          ),
        ],
      ),
    );
  }

  /// Without room for it, how the lines are drawn moves into the menu.
  Widget _toolbar(Widget search, StagingState staging, {required bool tight}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
        child: Row(
          children: [
            Expanded(child: search),
            const SizedBox(width: 6),
            if (!tight) ...const [
              WordDiffToggle(),
              SplitDiffToggle(),
              FileListModeToggle(),
              SizedBox(width: 6),
            ],
            AppButton(
              label: _filter.text.isEmpty ? 'Take all' : 'Take shown',
              compact: true,
              onPressed: _shown.any((f) => staging.takes(f) != true)
                  ? () => _queue.takeFiles(_shown, take: true)
                  : null,
            ),
            Builder(
              builder: (anchor) => AppIconButton(
                icon: Icons.more_vert,
                tooltip: 'More for all files',
                onPressed: () => unawaited(_sheetMenu(anchor, tight: tight)),
              ),
            ),
          ],
        ),
      );

  Widget _list(StagingState staging, _Stop? cursor) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: SelectionArea(
      focusNode: _focus,
      // A right click has the menu of the line.
      contextMenuBuilder: null,
      child: SelectionContainer(
        delegate: _selection,
        child: SingleChildScrollView(
          controller: _scroll,
          child: WindowedColumn(
            top: 0,
            extents: [for (final item in _items) item.height],
            itemBuilder: (context, i) => _item(i, staging, cursor),
          ),
        ),
      ),
    ),
  );

  Widget _item(int index, StagingState staging, _Stop? cursor) {
    final item = _items[index];
    final file = item.file;
    final isHere = identical(cursor?.item, item);
    final onHeader = isHere && cursor!.line == null;
    void toggleOpen() => _setOpen(item, open: item.closed);
    if (file == null) {
      return SheetFolder(
        name: item.name,
        indent: item.depth * 14,
        height: _folder,
        closed: item.closed,
        current: onHeader,
        onToggleOpen: toggleOpen,
      );
    }
    final here = (item: item, block: null, line: null);
    final tops = <double>[];
    var at = item.top + _header + 1;
    for (final height in item.blocks) {
      tops.add(at);
      at += height;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetFileHeader(
          file: file,
          name: item.name,
          indent: item.depth * 14,
          height: _header,
          closed: item.closed,
          current: onHeader,
          takes: staging.takes(file),
          takenLines: staging.takenLines(file),
          onToggleOpen: toggleOpen,
          onTake: () {
            _focus.requestFocus();
            _moveCursor(here);
            // To take a conflict is to call it resolved: the menu says so.
            if (!file.isConflicted) _toggleFiles([file]);
          },
          onMenu: (details) => unawaited(_menu(here, details.globalPosition)),
          onStash: file.isConflicted ? null : () => unawaited(_stashFile(file)),
          onDiscard: file.onDisk && !file.isConflicted
              ? () => unawaited(_discardFile(file))
              : null,
        ),
        SizedBox(
          height: 1,
          child: ColoredBox(color: AppPalette.of(context).border),
        ),
        if (!item.closed && file.blocks.isNotEmpty)
          WindowedColumn(
            top: item.top + _header + 1,
            extents: item.blocks,
            itemBuilder: (context, i) => _block(
              item,
              (index, i),
              tops[i],
              staging,
              isHere ? cursor!.line : null,
            ),
          ),
        if (item.tail case final tail? when !item.closed) ...[
          MeasuredHeight(
            onHeight: (height) {
              if (_place.tails[item.path] != height) {
                setState(() => _place.tails[item.path] = height);
              }
            },
            child: tail,
          ),
          const SizedBox(height: _underLines),
        ],
      ],
    );
  }

  Widget _block(
    _Item item,
    (int, int) key,
    double top,
    StagingState staging,
    SheetLine? cursor,
  ) {
    final file = item.file!;
    final block = file.blocks[key.$2];
    final marked = _marked?.path == file.path
        ? _marked!.lines
        : const <DiffLine>{};
    final canPatch =
        file.byLine &&
        file.unstaged != null &&
        canSelectPatch(file.unstaged!) &&
        _onlyOnDisk(file, block.changes).isNotEmpty;
    void patch(PatchAction action) =>
        unawaited(_patch(file, block.changes, action, block: true));
    final here = (item: item, block: block, line: null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetBlockHeader(
          block: block,
          height: _blockHeader,
          taken: block.changes.every((line) => staging.isTaken(file, line)),
          onTake: () {
            _focus.requestFocus();
            _toggleBlock(item, block);
          },
          onMenu: (details) => unawaited(_menu(here, details.globalPosition)),
          onStash: canPatch ? () => patch(PatchAction.stash) : null,
          onDiscard: canPatch ? () => patch(PatchAction.discard) : null,
        ),
        HunkLines(
          lines: block.diffLines,
          language: languageForPath(file.path),
          rows: _rowsOf(block),
          singleGutter: true,
          roomUnder: _underLines,
          place: (
            top: top + _blockHeader,
            selection: _selection,
            key: key,
          ),
          onShowInFull: (lines) => setState(() {
            _inFull.addAll(lines);
            _rows.remove(block);
            _counts.remove(block);
          }),
          wrapPiece: (piece, row) {
            final line = block[piece.line];
            if (!line.isChange) return row;
            final stop = (item: item, block: block, line: line);
            return SheetLineRow(
              line: line.line,
              taken: staging.isTaken(file, line),
              current: identical(cursor, line),
              marked: marked.contains(line.line),
              onTap: () => _onLine(stop),
              onMenu: (details) =>
                  unawaited(_menu(stop, details.globalPosition)),
              child: row,
            );
          },
        ),
      ],
    );
  }
}
