import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/undo_actions.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/shell/branch_drawer.dart';
import 'package:gitopen/ui/shell/refresh_shown.dart';
import 'package:gitopen/ui/shell/repo_selector.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';
import 'package:gitopen/ui/sidebar/remotes_section.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/branch_dropdown.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';
import 'package:gitopen/ui/toolbar/open_dropdown.dart';
import 'package:gitopen/ui/toolbar/repo_action.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// A single command-palette entry. [run] is executed by the caller with a
/// live [BuildContext] and [WidgetRef] AFTER the palette closes — so actions
/// that need a mounted context / ref (checkout, dialogs, the git controller)
/// keep working instead of firing on the dialog's disposed element.
class PaletteCommand {
  const PaletteCommand({
    required this.label,
    required this.icon,
    required this.run,
    this.category,
    this.shortcut,
  });
  final String label;
  final String? category;
  final IconData icon;

  /// Its shortcut, by the name in the settings.
  final String? shortcut;
  final RepoAction run;
}

/// Fork/VS Code-style command palette. Open with the configured shortcut
/// (Ctrl+P by default); type to filter actions and branches, ↑/↓ to move,
/// Enter to run, Esc to dismiss. [show] returns the chosen command (or null);
/// the caller runs it so the action has a live context/ref.
class CommandPalette extends ConsumerStatefulWidget {
  const CommandPalette({super.key});

  static Future<PaletteCommand?> show(BuildContext context) {
    return showDialog<PaletteCommand>(
      context: context,
      animationStyle: AnimationStyle.noAnimation,
      barrierColor: AppPalette.of(context).scrim,
      builder: (_) => const CommandPalette(),
    );
  }

  @override
  ConsumerState<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends ConsumerState<CommandPalette> {
  final _queryCtl = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  int _selected = 0;

  /// How far from the top of the window it opens.
  static const double _top = 90;
  static const double _categoryWidth = 88;
  static const double _shortcutWidth = 128;

  @override
  void dispose() {
    _queryCtl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  RepoLocation? get _activeRepo {
    final id = ref.read(activeWorkspaceIdProvider);
    if (id == null) return null;
    return ref
        .read(workspaceManagerProvider)
        .firstWhereOrNull((w) => w.location.id == id)
        ?.location;
  }

  /// The entries of a menu of the window, under [category].
  Iterable<PaletteCommand> _menu(
    String category,
    List<RepoActionEntry> entries,
  ) => [
    for (final entry in entries)
      if (entry case AppMenuItem(enabled: true, :final icon?))
        PaletteCommand(
          label: entry.label,
          shortcut: entry.shortcut,
          category: category,
          icon: icon,
          run: entry.value,
        ),
  ];

  /// The commits not pushed yet that what is taken can go into.
  Iterable<PaletteCommand> _additions(RepoLocation repo) {
    if (!hasTakenIn(ref.watch(repoStatusProvider(repo)).value)) return const [];
    return [
      for (final commit
          in ref.watch(unpushedProvider(repo)).value?.commits ??
              const <CommitInfo>[])
        PaletteCommand(
          label:
              'Add what is taken to “${nameOfCommit(commit)}” '
              '(${commit.sha.short()})',
          category: 'Git',
          icon: Icons.move_down,
          run: (ctx, ref) {
            showView(ref, MainView.changes);
            return askToAdd(ref, repo, commit);
          },
        ),
    ];
  }

  List<PaletteCommand> _allCommands() {
    final repo = _activeRepo;
    PaletteCommand view(
      String label,
      IconData icon,
      String shortcut,
      void Function(WidgetRef ref) show,
    ) => PaletteCommand(
      label: label,
      category: 'View',
      icon: icon,
      shortcut: shortcut,
      run: (ctx, ref) async => show(ref),
    );

    return [
      if (repo != null) ..._repoCommands(repo, view),
      view(
        'Activity',
        Icons.show_chart,
        'viewActivity',
        (ref) => showView(ref, MainView.activity),
      ),
      view(
        'All repositories',
        Icons.table_rows_outlined,
        'viewRepositories',
        (ref) => showView(ref, MainView.repositories),
      ),
      PaletteCommand(
        label: 'Switch repository…',
        category: 'App',
        icon: Icons.swap_vert,
        shortcut: 'openRepoSelector',
        run: (ctx, ref) async => ref.read(repoPopoverProvider).show(),
      ),
      PaletteCommand(
        label: 'Open repository…',
        category: 'App',
        icon: Icons.folder_open,
        run: (ctx, ref) => openRepository(ref),
      ),
      PaletteCommand(
        label: 'Open folder of repos…',
        category: 'App',
        icon: Icons.folder_copy,
        run: (ctx, ref) => openReposFolder(ref),
      ),
      const PaletteCommand(
        label: 'Clone repository…',
        category: 'App',
        icon: Icons.download,
        run: cloneRepository,
      ),
      PaletteCommand(
        label: 'Keyboard shortcuts',
        category: 'App',
        icon: Icons.keyboard_outlined,
        run: (ctx, ref) async =>
            openSettingsSection(ref, SettingsSectionId.keybindings),
      ),
      PaletteCommand(
        label: 'Authentication and GitHub',
        category: 'Settings',
        icon: Icons.key_outlined,
        run: (ctx, ref) async =>
            openSettingsSection(ref, SettingsSectionId.authentication),
      ),
      PaletteCommand(
        label: 'About and updates',
        category: 'Settings',
        icon: Icons.info_outline,
        run: (ctx, ref) async =>
            openSettingsSection(ref, SettingsSectionId.about),
      ),
      PaletteCommand(
        label: 'Open settings',
        category: 'App',
        icon: Icons.settings,
        shortcut: 'openSettings',
        run: (ctx, ref) async =>
            ref.read(settingsOpenProvider.notifier).state = true,
      ),
    ];
  }

  List<PaletteCommand> _repoCommands(
    RepoLocation repo,
    PaletteCommand Function(
      String label,
      IconData icon,
      String shortcut,
      void Function(WidgetRef ref) show,
    )
    view,
  ) => [
    PaletteCommand(
      label: 'Fetch',
      category: 'Git',
      icon: Icons.cloud_download_outlined,
      shortcut: 'fetch',
      run: (ctx, ref) =>
          ref.read(gitActionsControllerProvider).fetch(ctx, repo),
    ),
    PaletteCommand(
      label: 'Pull',
      shortcut: 'pull',
      category: 'Git',
      icon: Icons.south,
      run: (ctx, ref) => SyncActions(ctx, ref).pull(repo),
    ),
    ..._menu(
      'Git',
      pullActions(
        repo,
        strategy: ref.read(appSettingsProvider).defaultPullStrategy,
      ).skip(1).toList(),
    ),
    PaletteCommand(
      label: 'Push',
      shortcut: 'push',
      category: 'Git',
      icon: Icons.north,
      run: (ctx, ref) => SyncActions(ctx, ref).push(repo),
    ),
    ..._menu('Git', pushActions(repo)),
    ..._additions(repo),
    PaletteCommand(
      label: 'Merge or move the current branch…',
      category: 'Git',
      icon: Icons.merge_type,
      run: (ctx, ref) => openBranchPreview(ref, repo),
    ),
    PaletteCommand(
      label: 'Update the stack of the current branch…',
      category: 'Git',
      icon: Icons.layers_outlined,
      run: (ctx, ref) => openStackUpdate(ref, repo),
    ),
    PaletteCommand(
      label: 'Commit',
      category: 'Git',
      icon: Icons.check,
      shortcut: 'commit',
      run: (ctx, ref) async => askToCommit(ref, repo),
    ),
    PaletteCommand(
      label: 'Commit and push',
      category: 'Git',
      icon: Icons.done_all,
      shortcut: 'commitAndPush',
      run: (ctx, ref) async => askToCommit(ref, repo, thenPush: true),
    ),
    PaletteCommand(
      label: 'Go to the commit message',
      category: 'Git',
      icon: Icons.edit_outlined,
      shortcut: 'focusMessage',
      run: (ctx, ref) async => focusCommitMessage(ref, repo),
    ),
    PaletteCommand(
      label: 'Amend',
      category: 'Git',
      icon: Icons.edit_note,
      shortcut: 'amend',
      run: (ctx, ref) async => focusCommitMessage(ref, repo, amend: true),
    ),
    if (ref.read(operationsProvider.notifier).undoable(repo) case final op?)
      PaletteCommand(
        label: 'Undo: ${op.title}',
        category: 'Git',
        icon: Icons.undo,
        shortcut: 'undo',
        run: (ctx, ref) => ref.read(undoActionsProvider).undo(ctx, op),
      ),
    if (ref.read(operationsProvider.notifier).redoable(repo) case final op?)
      PaletteCommand(
        label: 'Redo: ${op.label.substring('Undo '.length)}',
        category: 'Git',
        icon: Icons.redo,
        shortcut: 'redo',
        run: (ctx, ref) => ref.read(undoActionsProvider).undo(ctx, op),
      ),
    PaletteCommand(
      label: 'Refresh',
      category: 'Git',
      icon: Icons.refresh,
      shortcut: 'refresh',
      run: (ctx, ref) async => refreshShown(ref, repo),
    ),
    ..._menu(
      'Branch',
      branchActions(
        repo,
        deleting: ref
            .read(busyProvider)
            .isRunning('${repo.id.value}/branch-delete-batch'),
      ),
    ),
    ..._menu(
      'Stash',
      stashActions(repo, selected: ref.read(selectedChangeProvider(repo))),
    ),
    if (ref.read(selectedChangeProvider(repo)) case (:final path, :final entry))
      PaletteCommand(
        label: 'File history of $path',
        category: 'Repository',
        icon: Icons.history,
        run: (ctx, ref) async => openFileHistory(
          ref,
          repo,
          path,
          committedPath: entry.oldPath,
        ),
      ),
    PaletteCommand(
      label: 'Add remote…',
      category: 'Repository',
      icon: Icons.add,
      run: (ctx, ref) => addRemote(ctx, ref, repo),
    ),
    PaletteCommand(
      label: 'Create tag…',
      category: 'Repository',
      icon: Icons.local_offer_outlined,
      run: (ctx, ref) => TagCreateDialog.show(ctx, repo),
    ),
    PaletteCommand(
      label: 'Add worktree…',
      category: 'Repository',
      icon: Icons.add,
      run: (ctx, ref) =>
          addWorktree(ctx, repo, () => refreshSidebar(ref, repo)),
    ),
    ..._menu(
      'Repository',
      repositoryActions(
        repo,
        editors: ref.read(availableEditorsProvider).value ?? const [],
        account: ref.read(repoGitProfileProvider(repo)).value,
      ),
    ),
    view(
      'Search commits',
      Icons.search,
      'searchCommits',
      focusCommitSearch,
    ),
    view(
      'History',
      Icons.account_tree_outlined,
      'viewHistory',
      (ref) => showView(ref, MainView.graph),
    ),
    view(
      'Changes',
      Icons.edit_note,
      'viewChanges',
      (ref) => showView(ref, MainView.changes),
    ),
    // Without its place in the rail, a view has nothing to show.
    if (ref.read(githubSlugProvider(repo)).value != null)
      view(
        'Pull requests',
        Icons.cloud_outlined,
        'viewPullRequests',
        (ref) => showView(ref, MainView.github),
      ),
    if (ref.read(gitLfsStatusProvider(repo)).value case final lfs?
        when lfs.isRepoConfigured || lfs.hasAttributes)
      view(
        'Git LFS',
        Icons.storage_outlined,
        'viewLfs',
        (ref) => showView(ref, MainView.lfs),
      ),
    view(
      'Open or close the branches',
      Icons.alt_route,
      'toggleBranches',
      toggleBranchDrawer,
    ),
    view(
      'Stashes',
      Icons.inventory_2_outlined,
      'showStashes',
      showStashes,
    ),
    // Checkout entries for the cached local branches (skip the current one).
    for (final b in ref.read(branchesProvider(repo)).value ?? const <Branch>[])
      if (!b.isRemote && !b.isCurrent)
        PaletteCommand(
          label: 'Checkout ${b.name}',
          category: 'Branch',
          icon: Icons.swap_horiz,
          run: (ctx, ref) async {
            await safeCheckout(
              context: ctx,
              ref: ref,
              repo: repo,
              targetRef: b.name,
            );
          },
        ),
  ];

  List<PaletteCommand> _filtered(List<PaletteCommand> all) {
    final q = _queryCtl.text.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where((c) => '${c.category} ${c.label}'.toLowerCase().contains(q))
        .toList();
  }

  void _move(int delta, int count) {
    if (count == 0) return;
    setState(() => _selected = (_selected + delta).clamp(0, count - 1));
    final position = _scroll.position;
    final rowHeight = AppSpacing.of(context).listRowHeight;
    final top = _selected * rowHeight;
    if (top < position.pixels) {
      position.jumpTo(top);
    } else if (top + rowHeight > position.pixels + position.viewportDimension) {
      position.jumpTo(top + rowHeight - position.viewportDimension);
    }
  }

  void _pick(PaletteCommand c) => Navigator.of(context).pop(c);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final radii = AppRadii.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final bindings = ref.watch(appSettingsProvider).keybindings;
    final filtered = _filtered(_allCommands());
    if (_selected >= filtered.length) {
      _selected = filtered.isEmpty ? 0 : filtered.length - 1;
    }

    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: EdgeInsets.fromLTRB(
        spacing.lg,
        _top,
        spacing.lg,
        spacing.lg,
      ),
      backgroundColor: palette.bg2,
      shape: RoundedRectangleBorder(
        borderRadius: radii.dialogRadius,
        side: BorderSide(color: palette.border),
      ),
      child: SizedBox(
        width: AppDialog.wide,
        child: Focus(
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            switch (event.logicalKey) {
              case LogicalKeyboardKey.arrowDown:
                _move(1, filtered.length);
                return KeyEventResult.handled;
              case LogicalKeyboardKey.arrowUp:
                _move(-1, filtered.length);
                return KeyEventResult.handled;
              case LogicalKeyboardKey.enter:
              case LogicalKeyboardKey.numpadEnter:
                if (filtered.isNotEmpty) _pick(filtered[_selected]);
                return KeyEventResult.handled;
              case LogicalKeyboardKey.escape:
                Navigator.of(context).pop();
                return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.all(spacing.sm),
                child: TextField(
                  controller: _queryCtl,
                  focusNode: _focus,
                  autofocus: true,
                  onChanged: (_) {
                    setState(() => _selected = 0);
                    if (_scroll.hasClients) _scroll.jumpTo(0);
                  },
                  style: typography.body.copyWith(color: palette.fg0),
                  textAlignVertical: TextAlignVertical.center,
                  decoration: InputDecoration(
                    isCollapsed: true,
                    prefixIcon: Icon(
                      Icons.search,
                      size: spacing.lg,
                      color: palette.fg2,
                    ),
                    hintText: 'Type a command or branch…',
                    hintStyle: typography.body.copyWith(color: palette.fg2),
                    border: InputBorder.none,
                  ),
                ),
              ),
              Divider(height: 1, color: palette.border),
              Flexible(
                child: filtered.isEmpty
                    ? Padding(
                        padding: EdgeInsets.all(spacing.xl),
                        child: Text(
                          'No matching commands',
                          style: typography.body.copyWith(color: palette.fg2),
                        ),
                      )
                    : Padding(
                        padding: EdgeInsets.all(spacing.xs),
                        child: ListView.builder(
                          controller: _scroll,
                          shrinkWrap: true,
                          itemExtent: spacing.listRowHeight,
                          itemCount: filtered.length,
                          itemBuilder: (_, i) => _buildRow(
                            context,
                            filtered[i],
                            bindings[filtered[i].shortcut],
                            selected: i == _selected,
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    PaletteCommand command,
    LogicalKeySet? keys, {
    required bool selected,
  }) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return AppInteractiveSurface(
      onTap: () => _pick(command),
      selected: selected,
      focused: selected,
      semanticLabel: command.label,
      padding: EdgeInsets.symmetric(horizontal: spacing.sm),
      borderRadius: AppRadii.of(context).rowRadius,
      child: (context, visual) => Row(
        children: [
          Icon(
            command.icon,
            size: spacing.regularIconSize,
            color: visual.foreground,
          ),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Text(
              command.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: typography.body.copyWith(color: palette.fg0),
            ),
          ),
          SizedBox(width: spacing.sm),
          // Columns of their own, so the words line up from row to row.
          SizedBox(
            width: _categoryWidth,
            child: Text(
              command.category ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: typography.meta.copyWith(color: palette.fg2),
            ),
          ),
          SizedBox(
            width: _shortcutWidth,
            child: Text(
              keys == null ? '' : shortcutLabel(keys),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: typography.meta.copyWith(color: palette.fg2),
            ),
          ),
        ],
      ),
    );
  }
}
