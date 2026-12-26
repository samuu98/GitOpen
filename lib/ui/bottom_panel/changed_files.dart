import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/file_kind_badge.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The files of a commit. Leaving the commit stops its git process.
final commitFilesProvider = FutureProvider.family
    .autoDispose<List<FileDiff>, ({RepoLocation repo, CommitSha sha})>((
      ref,
      key,
    ) {
      final left = Completer<void>();
      ref.onDispose(left.complete);
      return ref
          .watch(gitReadOperationsProvider)
          .getCommitFiles(key.repo, key.sha, cancel: left.future);
    });

/// The changed files of a commit, building the rows in view only. The current
/// one is marked, and choosing another tells it. The list is one stop of the
/// Tab key, and the arrows choose.
class ChangedFiles extends StatefulWidget {
  const ChangedFiles({
    required this.files,
    required this.current,
    required this.onChoose,
    super.key,
    this.onHistory,
  });

  final List<FileDiff> files;

  /// Path of the file the diff is at.
  final ValueListenable<String?> current;
  final ValueChanged<String> onChoose;

  /// Opens the history of a file, from the menu of its row.
  final ValueChanged<String>? onHistory;

  @override
  State<ChangedFiles> createState() => _ChangedFilesState();
}

class _ChangedFilesState extends State<ChangedFiles> {
  final FocusNode _focus = FocusNode(debugLabel: 'changed files');
  final ScrollController _scroll = ScrollController();

  /// The focus came from a click: it needs no ring.
  bool _clicked = false;
  final _prototype = GlobalKey();
  String? _menuPath;

  double get _rowHeight => _prototype.currentContext!.size!.height;

  @override
  void initState() {
    super.initState();
    widget.current.addListener(_follow);
  }

  @override
  void didUpdateWidget(ChangedFiles oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current == widget.current) return;
    oldWidget.current.removeListener(_follow);
    widget.current.addListener(_follow);
  }

  @override
  void dispose() {
    widget.current.removeListener(_follow);
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The marked file: the first while the diff is not there to say.
  int get _index => math.max(
    0,
    widget.files.indexWhere((file) => file.path == widget.current.value),
  );

  /// Keeps the marked file in view.
  void _follow() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final view = position.viewportDimension;
    final row = _rowHeight;
    final top = _index * row;
    final to = top < position.pixels
        ? top
        : top + row > position.pixels + view
        ? top + row - view
        : null;
    if (to != null) {
      position.jumpTo(math.min(math.max(0, to), position.maxScrollExtent));
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || widget.files.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (widget.onHistory != null &&
        (event.logicalKey == LogicalKeyboardKey.contextMenu ||
            event.logicalKey == LogicalKeyboardKey.f10 &&
                HardwareKeyboard.instance.isShiftPressed)) {
      _follow();
      final list = context.findRenderObject()! as RenderBox;
      final position = _scroll.position;
      final row = _rowHeight;
      final below = math.min(
        (_index + 1) * row - position.pixels,
        list.size.height,
      );
      unawaited(
        _showMenu(
          widget.files[_index],
          list.localToGlobal(Offset(AppSpacing.of(context).xl, below)),
        ),
      );
      return KeyEventResult.handled;
    }
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => _index + 1,
      LogicalKeyboardKey.arrowUp => _index - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => widget.files.length - 1,
      LogicalKeyboardKey.enter || LogicalKeyboardKey.space => _index,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    if (_clicked) setState(() => _clicked = false);
    widget.onChoose(widget.files[to.clamp(0, widget.files.length - 1)].path);
    return KeyEventResult.handled;
  }

  Future<void> _showMenu(FileDiff file, Offset at) async {
    setState(() => _menuPath = file.path);
    final chosen = await AppContextMenu.show<String>(
      context,
      globalPosition: at,
      entries: const [
        AppMenuItem(
          value: 'history',
          label: 'File history',
          icon: Icons.history,
        ),
      ],
    );
    if (!mounted) return;
    setState(() => _menuPath = null);
    if (chosen == 'history') widget.onHistory?.call(file.path);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.files.isEmpty) return const SizedBox.shrink();
    return Focus(
      focusNode: _focus,
      includeSemantics: false,
      onKeyEvent: _onKey,
      child: ListenableBuilder(
        listenable: Listenable.merge([widget.current, _focus]),
        builder: (context, _) => ListView.builder(
          controller: _scroll,
          padding: EdgeInsets.zero,
          prototypeItem: KeyedSubtree(key: _prototype, child: _row(0)),
          itemCount: widget.files.length,
          itemBuilder: (context, i) => _row(i),
        ),
      ),
    );
  }

  Widget _row(int i) {
    final file = widget.files[i];
    final current = i == _index;
    final focused = _focus.hasPrimaryFocus && i == _index;
    return _ChangedFileRow(
      file: file,
      current: current,
      focused: focused,
      showFocus: file.path == _menuPath || focused && !_clicked,
      onTap: () {
        _clicked = true;
        _focus.requestFocus();
        widget.onChoose(file.path);
      },
      onMenu: widget.onHistory == null ? null : (at) => _showMenu(file, at),
    );
  }
}

class _ChangedFileRow extends StatelessWidget {
  const _ChangedFileRow({
    required this.file,
    required this.current,
    required this.focused,
    required this.showFocus,
    required this.onTap,
    required this.onMenu,
  });
  final FileDiff file;
  final bool current;
  final bool focused;
  final bool showFocus;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onMenu;

  @override
  Widget build(BuildContext context) {
    final onMenu = this.onMenu;
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final count = typography.meta.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final label = file.oldPath != null && file.oldPath != file.path
        ? '${file.oldPath} → ${file.path}'
        : file.path;
    final cut = file.path.lastIndexOf('/');
    return AppInteractiveSurface(
      onTap: onTap,
      onSecondaryTapDown: onMenu == null
          ? null
          : (details) => onMenu(details.globalPosition),
      tooltip: label,
      semanticLabel:
          '$label, ${file.changeKind.name}, ${file.linesAdded} lines added, '
          '${file.linesDeleted} removed',
      selected: current,
      focused: focused,
      visualStates: {if (showFocus) WidgetState.focused},
      selectedColor: palette.bg1,
      hoverColor: palette.bg3,
      borderRadius: AppRadii.of(context).signRadius,
      alignment: null,
      padding: EdgeInsets.symmetric(
        horizontal: spacing.xs,
        vertical: spacing.xxs,
      ),
      child: (context, visual) => Row(
        children: [
          FileKindBadge(kind: file.changeKind, compact: true),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: file.path.substring(cut + 1),
                style: typography.body.copyWith(color: palette.fg0),
                children: [
                  if (cut > 0)
                    TextSpan(
                      text: '  ${file.path.substring(0, cut)}',
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (file.linesAdded > 0) ...[
            SizedBox(width: spacing.xs),
            Text(
              '+${file.linesAdded}',
              style: count.copyWith(color: palette.onAdded),
            ),
          ],
          if (file.linesDeleted > 0) ...[
            SizedBox(width: spacing.xs),
            Text(
              '−${file.linesDeleted}',
              style: count.copyWith(color: palette.accentErr),
            ),
          ],
        ],
      ),
    );
  }
}
