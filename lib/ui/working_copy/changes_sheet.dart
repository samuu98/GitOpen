import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/expanding_search.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/shell/refresh_shown.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/sheet_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_entry.dart';
import 'package:gitopen/ui/working_copy/sheet_layout.dart';
import 'package:gitopen/ui/working_copy/sheet_menus.dart';
import 'package:gitopen/ui/working_copy/sheet_place.dart';
import 'package:gitopen/ui/working_copy/sheet_taking.dart';
import 'package:gitopen/ui/working_copy/sheet_toolbar.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// Lines that were just taken, with the place of those on screen.
typedef TakenRows = ({
  SheetFile file,
  List<({SheetLine? line, Rect rect})> rows,
});

/// Every changed file, one under the other, with its changed lines.
class ChangesSheet extends ConsumerStatefulWidget {
  const ChangesSheet({
    required this.repo,
    this.onTaken,
    super.key,
  });
  final RepoLocation repo;
  final ValueChanged<TakenRows>? onTaken;

  @override
  ConsumerState<ChangesSheet> createState() => _ChangesSheetState();
}

class _ChangesSheetState extends ConsumerState<ChangesSheet> {
  late final SheetPlace _place = ref.read(sheetPlaceProvider(widget.repo));
  late final SheetLayout _layout = SheetLayout(_place);
  late final DiffSelection _selection = DiffSelection(_layout.openRows);
  late final SheetActions _actions = SheetActions(ref, widget.repo);
  late final SheetTaking _taking = SheetTaking(
    ref,
    widget.repo,
    _actions,
    onChanged: _redraw,
    onTaken: _tellTaken,
  );
  late final SheetMenus _menus = SheetMenus(
    ref,
    widget.repo,
    _actions,
    _taking,
  );

  /// Made once it is known where everything stands.
  ScrollController? _scroll;
  final FocusNode _focus = ListFocusNode(debugLabel: 'changes');
  final FocusNode _lens = FocusNode(debugLabel: 'filter changes');
  final TextEditingController _filter = TextEditingController();
  final GlobalKey _viewport = GlobalKey();

  bool _asked = false;
  SheetStop? _menuStop;
  final ValueNotifier<int> _drawn = ValueNotifier(0);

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
    _scroll?.dispose();
    _selection.dispose();
    _drawn.dispose();
    _focus.dispose();
    _lens.dispose();
    _filter.dispose();
    super.dispose();
  }

  /// Lays out and draws the list again, and nothing around it.
  void _redraw() => _drawn.value++;

  List<SheetFile> get _files => ref.read(shownFilesProvider(widget.repo));

  /// The file the rest of the app acts on, as the stash menu does.
  void _tellSelected() {
    final path = _place.cursor?.path;
    ref
        .read(selectedFileProvider(widget.repo).notifier)
        .state = path == null || !_files.any((f) => f.path == path)
        ? null
        : (path: path, staged: false);
  }

  void _moveCursor(SheetStop stop, {bool reveal = false}) {
    _place.cursor = (path: stop.item.path, line: stop.line?.line);
    _tellSelected();
    _redraw();
    if (reveal) _reveal(stop);
  }

  // Layout -----------------------------------------------------------------

  List<SheetFile> get _shown => _found(_files);

  void _clearFilter() {
    setState(_filter.clear);
    _focus.requestFocus();
  }

  /// Those of [files] that the filter leaves.
  List<SheetFile> _found(List<SheetFile> files) {
    final words = _filter.text.trim().toLowerCase();
    if (words.isEmpty) return files;
    return [
      for (final file in files)
        if (file.path.toLowerCase().contains(words) ||
            (file.oldPath?.toLowerCase().contains(words) ?? false))
          file,
    ];
  }

  void _layOut(BuildContext context, WidgetRef ref) {
    final before = _layout.items;
    _layout.update(
      context,
      _shown,
      split: ref.watch(diffViewModeProvider) == DiffViewMode.sideBySide,
      wordDiff: ref.watch(wordDiffEnabledProvider),
      asTree: ref.watch(appSettingsProvider.select((s) => s.fileListsAsTree)),
      searching: _filter.text.isNotEmpty,
    );
    final scroll = _scroll ??= ScrollController(
      initialScrollOffset: _layout.openAt,
    )..addListener(_onScroll);
    if (scroll.hasClients) {
      // What is above the screen may have another height now: what is on it
      // stays where it is.
      final moved = movedSince(before, _layout.items, scroll.offset);
      if (moved != 0) scroll.position.correctBy(moved);
      _layout.keepPlace(scroll.offset);
    }
    _askForLines();
  }

  void _onScroll() {
    _layout.keepPlace(_scroll!.offset);
    _askForLines();
  }

  /// Has the lines of the files near the screen read, once it is drawn.
  void _askForLines() {
    if (_asked) return;
    _asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _asked = false;
      final scroll = _scroll!;
      if (!mounted || !scroll.hasClients) return;
      final start = scroll.offset;
      final end = start + scroll.position.viewportDimension;
      // Some together, and before they come into sight.
      ref
          .read(changesProvider(widget.repo).notifier)
          .want(
            ChangesPart.sheet,
            _layout.near(start, end),
            now: _layout.isMissing(start, end),
          );
    });
  }

  // Keys -------------------------------------------------------------------

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_focus.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final cursor = _layout.cursor;
    if (cursor == null || keys.isAltPressed) return KeyEventResult.ignored;
    final shift = keys.isShiftPressed;
    void menu({bool oneSide = false}) {
      _reveal(cursor);
      final rect = _rectOf(cursor);
      final box = context.findRenderObject()! as RenderBox;
      final at = box.localToGlobal(rect.bottomLeft + const Offset(48, 0));
      unawaited(_menu(cursor, at, oneSide: oneSide));
    }

    final isMenu =
        event.logicalKey == LogicalKeyboardKey.contextMenu ||
        event.logicalKey == LogicalKeyboardKey.f10 && shift;
    if (keys.isControlPressed || keys.isMetaPressed) {
      if (isMenu) {
        menu(oneSide: true);
        return KeyEventResult.handled;
      }
      if (event.logicalKey != LogicalKeyboardKey.space ||
          shift ||
          cursor.line == null) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) {
        _taking.toggle(context, cursor, oneSide: true);
      }
      return KeyEventResult.handled;
    }
    void go(SheetStop stop) {
      if (shift) {
        _taking
          ..mark(cursor, on: true)
          ..mark(stop, on: true);
      } else {
        _taking.unmark();
      }
      _moveCursor(stop, reveal: true);
    }

    void goBy(double pixels) {
      final stop = _layout.nearest(_layout.topOf(cursor) + pixels);
      go(stop == cursor ? _layout.next(cursor, down: pixels > 0) : stop);
    }

    final items = _layout.items;
    final page = _scroll!.position.viewportDimension - 2 * _layout.line;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        go(_layout.next(cursor, down: true));
      case LogicalKeyboardKey.arrowUp:
        go(_layout.next(cursor, down: false));
      case LogicalKeyboardKey.pageDown:
        goBy(page);
      case LogicalKeyboardKey.pageUp:
        goBy(-page);
      case LogicalKeyboardKey.home:
        go(_layout.stopsOf(items.first).first);
      case LogicalKeyboardKey.end:
        go(_layout.stopsOf(items.last).last);
      case LogicalKeyboardKey.arrowLeft:
        if (cursor.line == null) {
          _setOpen(cursor.item, open: false);
        } else {
          go(_layout.stopsOf(cursor.item).first);
        }
      case LogicalKeyboardKey.arrowRight:
        _setOpen(cursor.item, open: true);
      case LogicalKeyboardKey.enter when cursor.line == null:
        _setOpen(cursor.item, open: cursor.item.closed);
      case LogicalKeyboardKey.space when event is KeyRepeatEvent:
        break;
      case LogicalKeyboardKey.space when shift && cursor.block != null:
        _taking.toggleBlock(context, cursor.item, cursor.block!);
      case LogicalKeyboardKey.space:
        _toggle(cursor);
      case LogicalKeyboardKey.escape when _taking.marked != null:
        _taking.unmark();
        _redraw();
      case LogicalKeyboardKey.escape when _filter.text.isNotEmpty:
        _clearFilter();
      case _ when isMenu:
        menu();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _reveal(SheetStop stop) {
    final position = _scroll!.position;
    final line = _layout.line;
    final top = _layout.topOf(stop);
    final bottom = top + _layout.heightOf(stop);
    // A little of what comes next stays in sight.
    final margin = math.min(3 * line, position.viewportDimension / 4);
    if (top - margin < position.pixels) {
      position.jumpTo(math.max(0, top - margin));
    } else if (bottom + margin > position.pixels + position.viewportDimension) {
      position.jumpTo(
        math.min(
          position.maxScrollExtent,
          bottom + margin - position.viewportDimension,
        ),
      );
    }
  }

  /// In the coordinates of this widget.
  Rect _rectOf(SheetStop stop) {
    final view = _viewport.currentContext!.findRenderObject()! as RenderBox;
    final corner = view.localToGlobal(
      Offset.zero,
      ancestor: context.findRenderObject(),
    );
    return Rect.fromLTWH(
      corner.dx,
      corner.dy + _layout.topOf(stop) - _scroll!.offset,
      view.size.width,
      _layout.heightOf(stop),
    );
  }

  // Taking -----------------------------------------------------------------

  void _setOpen(SheetItem item, {required bool open}) {
    final file = item.file;
    if (file == null) {
      final closed = _place.closedFolders;
      open ? closed.remove(item.path) : closed.add(item.path);
    } else {
      _place.folded[item.path] = !open;
      if (open && (file.truncated || !file.isRead && file.startsFolded)) {
        ref
            .read(shownInFullProvider(widget.repo).notifier)
            .update((paths) => {...paths, item.path});
      }
    }
    _redraw();
  }

  /// Moves to [stop] by the pointer, or only back into the sheet.
  void _goTo(SheetStop? stop) {
    _focus.requestFocus();
    if (stop != null) _moveCursor(stop);
  }

  void _onLine(SheetStop stop) {
    _focus.requestFocus();
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed) {
      _moveCursor(stop);
      if (stop.item.file!.whole(stop.line!).length > 1) {
        return _taking.toggle(context, stop, oneSide: true);
      }
      return _taking.mark(stop);
    }
    if (keys.isShiftPressed) {
      final from = _layout.cursor;
      if (from?.line != null && from!.item.path == stop.item.path) {
        final lines = stop.item.file!.changes;
        final a = lines.indexOf(from.line!);
        final b = lines.indexOf(stop.line!);
        for (final line in lines.getRange(math.min(a, b), math.max(a, b) + 1)) {
          _taking.mark((item: stop.item, block: null, line: line), on: true);
        }
      } else {
        _taking.mark(stop, on: true);
      }
      return _moveCursor(stop);
    }
    _moveCursor(stop);
    _toggle(stop);
  }

  void _toggle(SheetStop stop) {
    if (stop.item.file == null) {
      return _setOpen(stop.item, open: stop.item.closed);
    }
    _taking.toggle(context, stop);
  }

  void _tellTaken(SheetFile file, Set<SheetLine>? lines) {
    final onTaken = widget.onTaken;
    final item = _layout.items.where((i) => i.file == file).firstOrNull;
    if (onTaken == null || item == null) return;
    onTaken((
      file: file,
      rows: _inView(
        lines == null
            ? [(item: item, block: null, line: null)]
            : _layout
                  .stopsOf(item)
                  .where((stop) => lines.contains(stop.line))
                  .take(200),
      ),
    ));
  }

  Future<void> _menu(SheetStop stop, Offset at, {required bool oneSide}) async {
    if (_menuStop != null) return;
    _menuStop = stop;
    _moveCursor(stop);
    try {
      if (stop.item.file == null) {
        await _menus.openFolder(context, stop.item.path, at, _shown);
      } else {
        await _menus.open(context, stop, at, oneSide: oneSide);
      }
    } finally {
      _menuStop = null;
      if (mounted) _redraw();
    }
  }

  Future<void> _sheetMenu(BuildContext anchor, {required bool tight}) async {
    final shown = _shown;
    final chosen = await _menus.openSheet(anchor, shown, tight: tight);
    if (!mounted) return;
    switch (chosen) {
      case SheetChoice.close || SheetChoice.open:
        for (final file in shown) {
          _place.folded[file.path] = chosen == SheetChoice.close;
        }
        _redraw();
      case _:
    }
  }

  List<({SheetLine? line, Rect rect})> _inView(Iterable<SheetStop> stops) {
    final box = context.findRenderObject()! as RenderBox;
    final view = Offset.zero & box.size;
    return [
      for (final stop in stops)
        if (_rectOf(stop) case final rect when view.contains(rect.center))
          (line: stop.line, rect: box.localToGlobal(rect.topLeft) & rect.size),
    ];
  }

  // Drawing ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // Only a successful commit removes the draft.
    ref.listen(
      commitDraftsProvider.select(
        (drafts) => drafts.containsKey(widget.repo.id.value),
      ),
      (hadDraft, hasDraft) {
        if (hadDraft == true &&
            !hasDraft &&
            ModalRoute.isCurrentOf(context) == true) {
          _focus.requestFocus();
        }
      },
    );
    final count =
        ref.watch(repoStatusProvider(widget.repo)).value?.changedFileCount ?? 0;
    return ExpandingSearch(
      title: '$count ${count == 1 ? 'file' : 'files'} changed',
      hint: 'Filter changed files',
      controller: _filter,
      lensFocus: _lens,
      onChanged: (_) => setState(() {
        if (_scroll!.hasClients) _scroll!.jumpTo(0);
      }),
      onSubmitted: () {
        if (_layout.items.isNotEmpty) _focus.requestFocus();
      },
      builder: (context, search) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Consumer(
            builder: (context, ref, _) {
              final staging = ref.watch(stagingProvider(widget.repo));
              final canTake = ref.watch(
                shownFilesProvider(widget.repo).select(
                  (files) => _found(files).any((f) => staging.takes(f) != true),
                ),
              );
              final keys = ref.watch(
                appSettingsProvider.select((s) => s.keybindings['refresh']),
              );
              return SheetToolbar(
                search: search,
                refreshTooltip: keys == null
                    ? 'Refresh'
                    : 'Refresh (${shortcutLabel(keys)})',
                onRefresh: () => refreshShown(this.ref, widget.repo),
                filtered: _filter.text.isNotEmpty,
                onTakeAll: canTake
                    ? () => unawaited(
                        _taking.takeFiles(context, _shown, take: true),
                      )
                    : null,
                onMenu: (anchor, {required tight}) =>
                    unawaited(_sheetMenu(anchor, tight: tight)),
              );
            },
          ),
          SizedBox(
            height: 1,
            child: ColoredBox(color: AppPalette.of(context).border),
          ),
          Expanded(
            key: _viewport,
            child: ValueListenableBuilder(
              valueListenable: _drawn,
              builder: (context, _, _) =>
                  Consumer(builder: (context, ref, _) => _list(context, ref)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, WidgetRef ref) {
    final staging = ref.watch(stagingProvider(widget.repo));
    ref.watch(shownFilesProvider(widget.repo));
    _layOut(context, ref);
    if (_layout.items.isEmpty) {
      return AppEmptyState(
        icon: Icons.search,
        title: 'No file has "${_filter.text.trim()}" in its name',
        actionIcon: Icons.clear,
        actionLabel: 'Clear',
        onAction: _clearFilter,
      );
    }
    final cursor = _menuStop ?? (_focus.hasFocus ? _layout.cursor : null);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: SelectionArea(
        focusNode: _focus,
        // A right click has the menu of the line.
        contextMenuBuilder: null,
        child: SelectionContainer(
          delegate: _selection,
          child: LayoutBuilder(
            builder: (context, constraints) {
              SheetEntry entry(int i) => SheetEntry(
                sheet: this.context,
                repo: widget.repo,
                layout: _layout,
                index: i,
                width: constraints.maxWidth,
                staging: staging,
                cursor: cursor?.item.path == _layout.items[i].path
                    ? cursor
                    : null,
                selection: _selection,
                actions: _actions,
                taking: _taking,
                menus: _menus,
                onSetOpen: _setOpen,
                onGo: _goTo,
                onLine: _onLine,
                onMenu: (stop, at) {
                  final keys = HardwareKeyboard.instance;
                  unawaited(
                    _menu(
                      stop,
                      at,
                      oneSide: keys.isControlPressed || keys.isMetaPressed,
                    ),
                  );
                },
                onChanged: _redraw,
              );
              return SingleChildScrollView(
                controller: _scroll,
                child: WindowedColumn(
                  top: 0,
                  extents: [for (final item in _layout.items) item.height],
                  itemBuilder: (context, i) => entry(i),
                  versionOf: (i) => entry(i).version,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
