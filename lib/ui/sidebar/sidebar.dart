import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/stack_mark.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/expanding_search.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/dialogs/add_worktree_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/sidebar/branch_tree.dart';
import 'package:gitopen/ui/sidebar/branch_tree_view.dart';
import 'package:gitopen/ui/sidebar/remotes_section.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/sidebar/stash_row.dart';
import 'package:gitopen/ui/sidebar/submodule_row.dart';
import 'package:gitopen/ui/sidebar/tag_row.dart';
import 'package:gitopen/ui/sidebar/worktree_row.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/branch_dropdown.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';

/// What the branch drawer holds: its filter, then branches, remotes, tags,
/// stashes, submodules and worktrees of [repo]. The rows live in their own
/// files; this one owns the panel and the sections.
class Sidebar extends ConsumerStatefulWidget {
  const Sidebar({required this.repo, required this.filterFocus, super.key});

  final RepoLocation repo;

  /// The focus of the lens, where the drawer puts the user when it opens.
  final FocusNode filterFocus;

  @override
  ConsumerState<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends ConsumerState<Sidebar> {
  final TextEditingController _filter = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _firstResult = FocusNode(debugLabel: 'first result');
  final GlobalKey _stashesHeader = GlobalKey();
  final FocusNode _stashesFocus = FocusNode(debugLabel: 'stashes');

  /// Shared by the stacks and the other local branches.
  ValueNotifier<BranchSelection> _localSelection = ValueNotifier(
    noBranchSelection,
  );

  @override
  void didUpdateWidget(Sidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repo.id != widget.repo.id) {
      _filter.clear();
      _localSelection = ValueNotifier(noBranchSelection);
    }
  }

  @override
  void dispose() {
    _filter.dispose();
    _scroll.dispose();
    _firstResult.dispose();
    _stashesFocus.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) refreshSidebar(ref, widget.repo);
  }

  void _onFilter(String text) {
    setState(() {});
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _goToFirstResult() {
    if (_firstResult.context != null) _firstResult.requestFocus();
  }

  /// Opens the stashes and brings them into view, once they are loaded.
  void _showStashes() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ref.read(drawerSectionRequestProvider) == null) return;
      ref.read(drawerSectionRequestProvider.notifier).state = null;
      if (_filter.text.isNotEmpty) setState(_filter.clear);
      final key = _sectionKey(widget.repo, DrawerSection.stashes);
      if (!ref.read(drawerToggledProvider).contains(key)) {
        toggleDrawerItem(ref, key);
      }
      _stashesFocus.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final header = _stashesHeader.currentContext;
        if (header != null) {
          unawaited(Scrollable.ensureVisible(header));
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    final spacing = AppSpacing.of(context);
    final pinned = ref.watch(
      appSettingsProvider.select((s) => s.branchDrawerPinned),
    );
    final async = ref.watch(sidebarDataProvider(repo));
    if (ref.watch(drawerSectionRequestProvider) != null && async.hasValue) {
      _showStashes();
    }
    return ExpandingSearch(
      title: 'Branches',
      hint: 'Filter branches and tags',
      controller: _filter,
      lensFocus: widget.filterFocus,
      onChanged: _onFilter,
      onSubmitted: _goToFirstResult,
      builder: (context, search) => ColoredBox(
        color: AppPalette.of(context).bg2,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.all(spacing.sm),
              child: Row(
                children: [
                  Expanded(
                    child: search,
                  ),
                  SizedBox(width: spacing.xs),
                  AppIconButton(
                    icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    tooltip: pinned ? 'Unpin' : 'Keep open beside the content',
                    selected: pinned,
                    onPressed: () {
                      // Unpinning must not close it as well.
                      ref.read(branchDrawerRequestProvider.notifier).state =
                          true;
                      unawaited(
                        ref
                            .read(appSettingsProvider.notifier)
                            .toggleBranchDrawerPin(),
                      );
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: async.when(
                // Keep the current branches/refs on screen while an
                // auto-refresh (fetch / focus regain) reloads in the
                // background — otherwise the whole panel flickers to a
                // spinner. Mirrors the commit graph panel.
                skipLoadingOnReload: true,
                data: _sections,
                loading: () => const AppLoadingState.list(rows: 10),
                error: (e, _) => AppErrorState(
                  message: 'Could not load the branches',
                  detail: '$e',
                  onRetry: () => ref.invalidate(sidebarDataProvider(repo)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sections(SidebarData all) {
    final repo = widget.repo;
    final filter = _filter.text.trim();
    final filtering = filter.isNotEmpty;
    // Drive the local-branch list (and its current-branch ✓ marker) from
    // localBranchesProvider directly instead of the bundled SidebarData. A
    // checkout refreshes that provider eagerly, so the green marker flips as
    // soon as `git branch` reloads — rather than waiting for the whole sidebar
    // (tags, stashes, submodules, worktrees…) to refetch atomically, which is
    // what made the highlight lag behind the actual branch switch.
    final localBranches =
        (ref.watch(localBranchesProvider(repo)).value ?? all.branches)
            .where((b) => !b.isRemote)
            .toList();
    final data = SidebarData(
      localBranches,
      all.tags,
      all.remotes,
      all.stashes,
      all.submodules,
      all.worktrees,
      remotesCut: all.remotesCut,
    ).matching(filter);
    final keys = ref.watch(appSettingsProvider.select((s) => s.keybindings));
    final pinnedSet = ref.watch(
      appSettingsProvider.select(
        (s) => s.pinnedBranches[repo.id.value] ?? const <String>[],
      ),
    );
    final pinnedBranches = localBranches
        .where((b) => pinnedSet.contains(b.fullName))
        .toList();

    // The filter looks for names, wherever they stand.
    final byName = {for (final b in localBranches) b.name: b};
    final parents =
        ref.watch(branchParentsProvider(repo)).value ??
        const BranchParents.none();
    final marks = ref.watch(stackMarksProvider(repo));
    final stacks = [
      if (!filtering)
        for (final stack in parents.stacks)
          if (stack.branches.every(byName.containsKey)) stack,
    ];
    // The current branch comes first, with its whole stack when it is in one.
    final own = stacks.indexWhere(
      (stack) => stack.branches.any((name) => byName[name]!.isCurrent),
    );
    if (own > 0) stacks.insert(0, stacks.removeAt(own));
    final stacked = {for (final stack in stacks) ...stack.branches};
    final stackNodes = [
      for (final stack in stacks)
        [
          for (final name in stack.branches)
            BranchTreeNode(name: name, fullPath: name, branch: byName[name]),
        ],
    ];
    final otherNodes = BranchTree.build(
      data.branches.where((b) => !stacked.contains(b.name)),
    );
    final current = [
      if (otherNodes.firstOrNull?.branch?.isCurrent ?? false)
        otherNodes.removeAt(0),
    ];
    final localNodes = [
      ...current,
      ...stackNodes.expand((nodes) => nodes),
      ...otherNodes,
    ];

    final counts = {
      DrawerSection.local: data.branches.length,
      DrawerSection.remotes: data.remotes.length,
      DrawerSection.tags: data.tags.length,
      DrawerSection.stashes: data.stashes.length,
      DrawerSection.submodules: data.submodules.length,
      DrawerSection.worktrees: data.worktrees.length,
    };
    final firstSection = counts.entries
        .where((entry) => entry.value > 0)
        .firstOrNull
        ?.key;
    if (filtering && firstSection == null) {
      final nothing = 'Nothing matches "$filter"';
      return _EmptyHint(all.remotesCut ? '$nothing. $_cutWords' : nothing);
    }
    FocusNode? firstOf(DrawerSection section, [int index = 0]) =>
        section == firstSection && index == 0 ? _firstResult : null;

    Widget section(
      DrawerSection section,
      String title, {
      required Widget sliver,
      List<Widget> actions = const [],
    }) => _Section(
      key: section == DrawerSection.stashes ? _stashesHeader : null,
      focusNode: section == DrawerSection.stashes ? _stashesFocus : null,
      toggleKey: _sectionKey(repo, section),
      title: title,
      count: counts[section] ?? pinnedBranches.length,
      openAtFirst:
          section == DrawerSection.pinned || section == DrawerSection.local,
      filtering: filtering,
      actions: actions,
      sliver: sliver,
    );

    return CustomScrollView(
      controller: _scroll,
      slivers: [
        if (pinnedBranches.isNotEmpty && !filtering)
          section(
            DrawerSection.pinned,
            'Pinned',
            sliver: BranchTreeView(
              nodes: [
                for (final b in pinnedBranches)
                  BranchTreeNode(
                    name: b.name,
                    fullPath: b.fullName,
                    branch: b,
                  ),
              ],
              repo: repo,
              parents: parents,
              marks: marks,
            ),
          ),
        if (!filtering || data.branches.isNotEmpty)
          section(
            DrawerSection.local,
            'Local branches',
            actions: [
              AppIconButton(
                icon: Icons.add,
                tooltip: withShortcut(
                  'New branch from HEAD…',
                  keys['newBranch'],
                ),
                onPressed: () => BranchCreateDialog.show(context, repo),
              ),
              BranchDropdown(repo: repo),
            ],
            sliver: SliverMainAxisGroup(
              slivers: [
                if (current.isNotEmpty)
                  BranchTreeView(
                    nodes: current,
                    repo: repo,
                    filter: filter,
                    firstBranchFocus: firstOf(DrawerSection.local),
                    parents: parents,
                    marks: marks,
                    section: localNodes,
                    selection: _localSelection,
                  ),
                for (final (i, stack) in stacks.indexed) ...[
                  SliverToBoxAdapter(child: _StackHeader(stack.trunk)),
                  BranchTreeView(
                    key: ValueKey(stack.branches.first),
                    nodes: stackNodes[i],
                    repo: repo,
                    isStack: true,
                    parents: parents,
                    marks: marks,
                    section: localNodes,
                    selection: _localSelection,
                  ),
                ],
                BranchTreeView(
                  nodes: otherNodes,
                  repo: repo,
                  filter: filter,
                  firstBranchFocus: current.isEmpty
                      ? firstOf(DrawerSection.local)
                      : null,
                  parents: parents,
                  marks: marks,
                  section: localNodes,
                  selection: _localSelection,
                ),
              ],
            ),
          ),
        if (!filtering || data.remotes.isNotEmpty || data.remotesCut)
          section(
            DrawerSection.remotes,
            'Remotes',
            actions: [AddRemoteIconButton(repo: repo, onChanged: _refresh)],
            sliver: data.remotes.isEmpty && !data.remotesCut
                ? SliverToBoxAdapter(
                    child: AddRemoteEmptyState(repo: repo, onChanged: _refresh),
                  )
                : SliverMainAxisGroup(
                    slivers: [
                      for (final (i, r) in data.remotes.indexed)
                        RemoteGroup(
                          key: ValueKey(r.name),
                          remote: r,
                          repo: repo,
                          onChanged: _refresh,
                          filter: filter,
                          firstFocus: firstOf(DrawerSection.remotes, i),
                        ),
                      if (data.remotesCut)
                        const SliverToBoxAdapter(child: _EmptyHint(_cutWords)),
                    ],
                  ),
          ),
        if (!filtering || data.tags.isNotEmpty)
          section(
            DrawerSection.tags,
            'Tags',
            actions: [_AddTagIconButton(repo: repo)],
            sliver: data.tags.isEmpty
                ? const SliverToBoxAdapter(child: _EmptyHint('No tags'))
                : SidebarRows(
                    count: data.tags.length,
                    row: (context, i) => TagRow(
                      tag: data.tags[i],
                      repo: repo,
                      focusNode: firstOf(DrawerSection.tags, i),
                    ),
                  ),
          ),
        if (!filtering || data.stashes.isNotEmpty)
          section(
            DrawerSection.stashes,
            'Stashes',
            actions: [
              AppIconButton(
                icon: Icons.add,
                tooltip: withShortcut('Stash changes…', keys['stash']),
                onPressed: () => StashActions(context, ref).stashSave(repo),
              ),
              StashDropdown(repo: repo),
            ],
            sliver: data.stashes.isEmpty
                ? const SliverToBoxAdapter(child: _EmptyHint('No stashes'))
                : SidebarRows(
                    count: data.stashes.length,
                    row: (context, i) => StashRow(
                      stash: data.stashes[i],
                      repo: repo,
                      focusNode: firstOf(DrawerSection.stashes, i),
                    ),
                  ),
          ),
        if (!filtering || data.submodules.isNotEmpty)
          section(
            DrawerSection.submodules,
            'Submodules',
            sliver: data.submodules.isEmpty
                ? const SliverToBoxAdapter(child: _EmptyHint('No submodules'))
                : SidebarRows(
                    count: data.submodules.length,
                    row: (context, i) => SubmoduleRow(
                      submodule: data.submodules[i],
                      repo: repo,
                      focusNode: firstOf(DrawerSection.submodules, i),
                    ),
                  ),
          ),
        if (!filtering || data.worktrees.isNotEmpty)
          section(
            DrawerSection.worktrees,
            'Worktrees',
            actions: [_AddWorktreeIconButton(repo: repo, onChanged: _refresh)],
            sliver: SidebarRows(
              count: data.worktrees.length,
              row: (context, i) => WorktreeRow(
                worktree: data.worktrees[i],
                repo: repo,
                focusNode: firstOf(DrawerSection.worktrees, i),
              ),
            ),
          ),
      ],
    );
  }
}

const _cutWords =
    'Reading the server branches took too long, so some are missing here.';

/// Says what the line under it stands on.
class _StackHeader extends StatelessWidget {
  const _StackHeader(this.trunk);

  final String trunk;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(kSidebarRowGlyphIndent, 4, 5, 2),
    child: Text(
      'Stack on $trunk',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.of(
        context,
      ).meta.copyWith(color: AppPalette.of(context).fg2),
    ),
  );
}

String _sectionKey(RepoLocation repo, DrawerSection section) =>
    '${repo.id.value}/section/${section.name}';

void refreshSidebar(WidgetRef ref, RepoLocation repo) => ref
  ..invalidate(sidebarDataProvider(repo))
  ..invalidate(gitReadOperationsProvider);

Future<void> addWorktree(
  BuildContext context,
  RepoLocation repo,
  VoidCallback onChanged,
) async {
  final created = await AddWorktreeDialog.show(context, repo);
  if (created) onChanged();
}

class _AddWorktreeIconButton extends ConsumerWidget {
  const _AddWorktreeIconButton({required this.repo, required this.onChanged});
  final RepoLocation repo;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppIconButton(
      icon: Icons.add,
      tooltip: 'Add worktree…',
      size: AppSpacing.of(context).compactControlHeight,
      onPressed: () => addWorktree(context, repo, onChanged),
    );
  }
}

class _AddTagIconButton extends ConsumerWidget {
  const _AddTagIconButton({required this.repo});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref
        .watch(busyProvider)
        .actions
        .any(
          (action) =>
              action.running &&
              action.key.startsWith('${repo.id.value}/tag-create:'),
        );
    if (pending) {
      return SizedBox(
        width: AppSpacing.of(context).compactControlHeight,
        height: AppSpacing.of(context).compactControlHeight,
        child: Center(
          child: SizedBox(
            width: AppSpacing.of(context).compactIconSize,
            height: AppSpacing.of(context).compactIconSize,
            child: const CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return AppIconButton(
      icon: Icons.add,
      tooltip: 'Create tag…',
      size: AppSpacing.of(context).compactControlHeight,
      onPressed: () => TagCreateDialog.show(context, repo),
    );
  }
}

class _Section extends ConsumerWidget {
  const _Section({
    required this.toggleKey,
    required this.title,
    required this.count,
    required this.openAtFirst,
    required this.filtering,
    required this.actions,
    required this.sliver,
    super.key,
    this.focusNode,
  });
  final String toggleKey;
  final String title;
  final int count;
  final bool openAtFirst;

  /// Shows the results whether the section was open or not.
  final bool filtering;
  final List<Widget> actions;
  final Widget sliver;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final open =
        isDrawerItemOpen(ref, toggleKey, atFirst: openAtFirst) || filtering;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Semantics(
            expanded: open,
            child: SidebarRowSurface(
              focusNode: focusNode,
              onTap: () => toggleDrawerItem(ref, toggleKey),
              child: Padding(
                padding: const EdgeInsets.only(
                  left: kSidebarChevronIndent - 1,
                  right: 6,
                ),
                child: Row(
                  children: [
                    Icon(
                      open ? Icons.expand_more : Icons.chevron_right,
                      size: AppSpacing.of(context).regularIconSize,
                      color: palette.fg3,
                    ),
                    const SizedBox(width: kSidebarGlyphGap),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          text: title,
                          style: typography.bodyStrong.copyWith(
                            color: palette.fg0,
                          ),
                          children: [
                            TextSpan(
                              text: '  $count',
                              style: typography.caption.copyWith(
                                color: palette.fg2,
                              ),
                            ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ...actions,
                  ],
                ),
              ),
            ),
          ),
        ),
        if (open)
          SliverPadding(
            padding: const EdgeInsets.only(bottom: 8),
            sliver: sliver,
          ),
      ],
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(
      left: kSidebarRowIndent,
      right: 14,
      top: 4,
      bottom: 4,
    ),
    child: Text(
      text,
      style: AppTypography.of(
        context,
      ).caption.copyWith(color: AppPalette.of(context).fg2),
    ),
  );
}
