import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/application/workspaces/repo_groups.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/repositories/fetch_all.dart';
import 'package:gitopen/ui/repositories/repositories_providers.dart';
import 'package:gitopen/ui/repositories/repository_row.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Asks a page reached with a shortcut to show which row has the keys.
class ShowKeysIntent extends Intent {
  const ShowKeysIntent();
}

/// Every repository of the list, with what waits in each.
class RepositoriesPage extends ConsumerStatefulWidget {
  const RepositoriesPage({super.key});

  @override
  ConsumerState<RepositoriesPage> createState() => _RepositoriesPageState();
}

class _RepositoriesPageState extends ConsumerState<RepositoriesPage> {
  final ScrollController _scroll = ScrollController();
  final FocusNode _table = ListFocusNode(debugLabel: 'all repositories');
  late final AppLifecycleListener _window;

  /// Moves "2 min ago" on. It reads nothing.
  late final Timer _minutes;

  /// Where the keys are: one stop of Tab for the whole table.
  RepoId? _at;
  RowPart _part = RowPart.row;

  /// The keys were used, so where they are is worth showing.
  bool _keys = false;

  /// The mouse moved after the last key. Where it only rests, the path it
  /// points at would cover the rows that the keys go through.
  bool _pointed = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onAnyKey);
    _window = AppLifecycleListener(onResume: _onResume);
    _minutes = Timer.periodic(
      const Duration(minutes: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onAnyKey);
    _window.dispose();
    _minutes.cancel();
    _scroll.dispose();
    _table.dispose();
    super.dispose();
  }

  bool _onAnyKey(KeyEvent event) {
    if (_pointed && event is KeyDownEvent) {
      Tooltip.dismissAllToolTips();
      setState(() => _pointed = false);
    }
    return false;
  }

  void _onHover(PointerHoverEvent event) {
    if (!_pointed && event.delta != Offset.zero) {
      setState(() => _pointed = true);
    }
  }

  void _onResume() {
    if (ref.read(appSettingsProvider).autoRefresh) {
      ref.read(repositoryGlancesProvider.notifier).readAll();
    }
  }

  void _open(RepoLocation repo, MainView view) =>
      unawaited(openKnownRepository(ref, repo, show: view));

  void _act(RepoLocation repo, RowPart part) => switch (part) {
    RowPart.row => _open(repo, MainView.graph),
    RowPart.changes => _open(repo, MainView.changes),
    RowPart.retry => ref.read(fetchAllProvider.notifier).fetch([repo]),
  };

  bool _waits(RepoLocation repo) =>
      (ref.read(repositoryGlancesProvider).glances[repo.id]?.needsAttention ??
          false) ||
      ref.read(fetchAllProvider).rows[repo.id] is FetchFailed;

  /// The groups as shown: by folder, or what waits before the rest.
  List<RepoGroup> _groups(List<RepoGroup> folders, {required bool toDoFirst}) {
    if (!toDoFirst) return folders;
    final all = [for (final folder in folders) ...folder.repos];
    final waiting = all.where(_waits).toList();
    final rest = all.where((repo) => !_waits(repo)).toList();
    return [
      if (waiting.isNotEmpty) (name: 'With something to do', repos: waiting),
      if (rest.isNotEmpty) (name: 'The others', repos: rest),
    ];
  }

  KeyEventResult _onKey(
    KeyEvent event,
    List<Object> lines,
    RepositoryColumns columns,
  ) {
    final keyboard = HardwareKeyboard.instance;
    final repos = lines.whereType<RepoLocation>().toList();
    if (event is KeyUpEvent ||
        repos.isEmpty ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final found = repos.indexWhere((repo) => repo.id == _at);
    final at = max(0, found);
    final parts = partsOf(
      ref.read(repositoryGlancesProvider).glances[repos[at].id],
      ref.read(fetchAllProvider).rows[repos[at].id],
    );
    final part = max(0, parts.indexOf(_part));
    // The first arrow only shows where the keys are.
    final step = _keys && found >= 0 ? 1 : 0;
    final (int, int) to;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.enter ||
          LogicalKeyboardKey.numpadEnter ||
          LogicalKeyboardKey.space:
        if (event is KeyDownEvent) _act(repos[at], parts[part]);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        to = (min(at + step, repos.length - 1), 0);
      case LogicalKeyboardKey.arrowUp:
        to = (max(at - step, 0), 0);
      case LogicalKeyboardKey.home:
        to = (0, 0);
      case LogicalKeyboardKey.end:
        to = (repos.length - 1, 0);
      case LogicalKeyboardKey.arrowRight:
        to = (at, min(part + step, parts.length - 1));
      case LogicalKeyboardKey.arrowLeft:
        to = (at, max(part - step, 0));
      default:
        return KeyEventResult.ignored;
    }
    final repo = repos[to.$1];
    setState(() {
      _keys = true;
      _at = repo.id;
      _part = parts[to.$2];
    });
    _reveal(lines, lines.indexOf(repo), columns);
    return KeyEventResult.handled;
  }

  void _showKeys(List<Object> lines, RepositoryColumns columns) {
    final repos = lines.whereType<RepoLocation>();
    if (repos.isEmpty) return;
    final repo = repos.firstWhere(
      (repo) => repo.id == _at,
      orElse: () => repos.first,
    );
    setState(() {
      _keys = true;
      _at = repo.id;
      _part = RowPart.row;
    });
    _reveal(lines, lines.indexOf(repo), columns);
  }

  /// Brings line [index] into view, the first with the heading above it.
  void _reveal(List<Object> lines, int index, RepositoryColumns columns) {
    final position = _scroll.position;
    var top = 0.0;
    for (final line in lines.take(index)) {
      top += _heightOf(line, columns);
    }
    final bottom = top + columns.rowHeight;
    if (index > 0 && lines[index - 1] is String) top -= columns.headingHeight;
    if (top < position.pixels) {
      position.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      position.jumpTo(bottom - position.viewportDimension);
    }
  }

  static double _heightOf(Object line, RepositoryColumns columns) =>
      line is String ? columns.headingHeight : columns.rowHeight;

  @override
  Widget build(BuildContext context) {
    final folders = groupsOf(ref.watch(repoOrganizerProvider));
    final known = ref.watch(repositoryGlancesProvider);
    final fetching = ref.watch(fetchAllProvider);
    final repos = [for (final folder in folders) ...folder.repos];
    if (repos.isEmpty) {
      return AppEmptyState(
        icon: Icons.table_rows_outlined,
        title: 'No repositories yet',
        message: 'Open one and it stays in this list, with what waits in it.',
        actionIcon: Icons.folder_open,
        actionLabel: 'Open repository…',
        onAction: () => unawaited(openRepository(ref)),
      );
    }
    // The headings and the repositories, in one list built as it scrolls.
    final lines = <Object>[
      for (final group in _groups(
        folders,
        toDoFirst: ref.watch(toDoFirstProvider),
      )) ...[?group.name, ...group.repos],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, repos, known, fetching),
        Expanded(
          child: LayoutBuilder(
            builder: (context, room) {
              final columns = RepositoryColumns.of(context, room.maxWidth);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: columns.width,
                  child: Column(
                    children: [
                      _titles(context, columns),
                      Expanded(
                        child: _tips(
                          _list(context, lines, columns, known, fetching),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _header(
    BuildContext context,
    List<RepoLocation> repos,
    GlancesState known,
    FetchAllState fetching,
  ) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final refresh = ref.watch(
      appSettingsProvider.select((s) => s.keybindings['refresh']),
    );
    return Padding(
      padding: EdgeInsets.all(spacing.lg),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: spacing.xl,
        runSpacing: spacing.sm,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'All repositories',
                  style: typography.pageTitle.copyWith(color: palette.fg0),
                ),
              ),
              Text(
                _summary(repos, known, fetching),
                style: typography.body.copyWith(color: palette.fg2),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedChoice<bool>(
                label: 'Order',
                options: const {false: 'List order', true: 'To do first'},
                value: ref.watch(toDoFirstProvider),
                onChanged: (value) =>
                    ref.read(toDoFirstProvider.notifier).state = value,
              ),
              SizedBox(width: spacing.sm),
              AppIconButton(
                icon: Icons.refresh,
                tooltip: withShortcut('Read them again', refresh),
                onPressed: ref.read(repositoryGlancesProvider.notifier).readAll,
              ),
              SizedBox(width: spacing.sm),
              ProgressButton(
                succeeded: fetching.succeeded,
                work: fetching.isRunning
                    ? ButtonWork(
                        name: 'Fetching',
                        phase: '${fetching.done} of ${fetching.total}',
                        fraction: fetching.done / fetching.total,
                        onCancel: ref.read(fetchAllProvider.notifier).stop,
                        cancelLabel: 'Stop',
                      )
                    : null,
                child: AppButton.primary(
                  label: 'Fetch all',
                  icon: Icons.cloud_download_outlined,
                  compact: true,
                  onPressed: () => ref.read(fetchAllProvider.notifier).fetch([
                    for (final repo in repos)
                      if (known.glances[repo.id] is! RepoUnreadable) repo,
                  ]),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _summary(
    List<RepoLocation> repos,
    GlancesState known,
    FetchAllState fetching,
  ) {
    if (fetching.isRunning) {
      return 'Fetching, ${fetching.done} of ${fetching.total} done';
    }
    final unread = repos
        .where((repo) => !known.glances.containsKey(repo.id))
        .length;
    if (unread > 0) {
      return 'Reading, ${repos.length - unread} of ${repos.length} done';
    }
    final waiting = repos.where(_waits).length;
    final count = repos.length == 1
        ? '1 repository'
        : '${repos.length} repositories';
    return waiting == 0
        ? '$count, nothing waiting'
        : '$count, $waiting with something to do';
  }

  Widget _titles(BuildContext context, RepositoryColumns columns) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).meta.copyWith(color: palette.fg2);
    Widget title(String text, [TextAlign align = TextAlign.left]) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      style: style,
    );
    return ExcludeSemantics(
      child: Container(
        height: columns.headingHeight - 8,
        // The border of a row takes a pixel of its padding.
        padding: EdgeInsets.symmetric(
          horizontal: AppSpacing.of(context).lg + 1,
        ),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: palette.border)),
        ),
        child: columns.row(
          name: title('Repository'),
          branch: title('Branch'),
          counts: Row(
            children: [
              for (final text in ['Changes', 'To push', 'To pull'])
                Expanded(child: title(text, TextAlign.right)),
            ],
          ),
          fetch: title('Last fetch'),
        ),
      ),
    );
  }

  Widget _list(
    BuildContext context,
    List<Object> lines,
    RepositoryColumns columns,
    GlancesState known,
    FetchAllState fetching,
  ) {
    final palette = AppPalette.of(context);
    return Actions(
      actions: {
        ShowKeysIntent: CallbackAction<ShowKeysIntent>(
          onInvoke: (_) => _showKeys(lines, columns),
        ),
      },
      child: Focus(
        focusNode: _table,
        autofocus: true,
        includeSemantics: false,
        // The rows are reached with the arrows.
        descendantsAreFocusable: false,
        // With a key down, it comes from the keyboard.
        onFocusChange: (focused) =>
            focused && HardwareKeyboard.instance.logicalKeysPressed.isNotEmpty
            ? _showKeys(lines, columns)
            : setState(() {}),
        onKeyEvent: (_, event) => _onKey(event, lines, columns),
        child: ListView.builder(
          controller: _scroll,
          itemCount: lines.length,
          itemExtentBuilder: (index, _) =>
              index < lines.length ? _heightOf(lines[index], columns) : null,
          itemBuilder: (context, index) {
            final line = lines[index];
            if (line is String) return _heading(context, line);
            final repo = line as RepoLocation;
            return DecoratedBox(
              key: ValueKey(repo.id),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: palette.border)),
              ),
              child: RepositoryRow(
                repo: repo,
                glance: known.glances[repo.id],
                fetch: fetching.rows[repo.id],
                columns: columns,
                focused: _keys && _table.hasFocus && repo.id == _at
                    ? _part
                    : null,
                onOpen: () => _act(repo, RowPart.row),
                onChanges: () => _act(repo, RowPart.changes),
                onRetry: () => _act(repo, RowPart.retry),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Shows what the mouse points at only once it moves.
  Widget _tips(Widget list) => MouseRegion(
    opaque: false,
    onHover: _onHover,
    child: TooltipVisibility(visible: _pointed, child: list),
  );

  Widget _heading(BuildContext context, String name) => Container(
    alignment: Alignment.bottomLeft,
    padding: EdgeInsets.fromLTRB(
      AppSpacing.of(context).lg + 1,
      0,
      AppSpacing.of(context).lg,
      AppSpacing.of(context).xs,
    ),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: AppPalette.of(context).border)),
    ),
    child: Semantics(
      header: true,
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.of(
          context,
        ).bodyStrong.copyWith(color: AppPalette.of(context).fg2),
      ),
    ),
  );
}
