import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/branch_visibility_provider.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/commit_graph/stack_mark.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/divergence_badge.dart';
import 'package:gitopen/ui/dialogs/branch_rename_dialog.dart';
import 'package:gitopen/ui/dialogs/compare_refs_dialog.dart';
import 'package:gitopen/ui/dialogs/delete_branch_dialog.dart';
import 'package:gitopen/ui/dialogs/interactive_rebase_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/sidebar/branch_tree.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/branch_picker_dialog.dart';

/// The full names of the selected branches, and where a range starts from.
typedef BranchSelection = ({Set<String> names, String? anchor});

const BranchSelection noBranchSelection = (names: {}, anchor: null);

final _unpublished = FutureProvider.autoDispose
    .family<Set<String>, RepoLocation>(
      (ref, repo) async {
        final git = ref.watch(gitReadOperationsProvider);
        await ref.watch(branchesProvider(repo).future);
        return git.unpublishedTips(repo);
      },
      retry: (_, _) => null,
    );

/// Renders a [BranchTreeNode] forest with collapsible folders, the
/// current-branch marker, per-ref visibility toggles and the branch context
/// menu (checkout / merge / rebase / rename / upstream / delete). A sliver, so
/// that thousands of branches build only the rows in view.
class BranchTreeView extends ConsumerStatefulWidget {
  const BranchTreeView({
    required this.nodes,
    required this.repo,
    super.key,
    this.depth = 0,
    this.filter = '',
    this.firstBranchFocus,
    this.isStack = false,
    this.parents = const BranchParents.none(),
    this.marks = const {},
    this.section,
    this.selection,
  });
  final List<BranchTreeNode> nodes;
  final int depth;
  final RepoLocation repo;

  /// The text [nodes] were filtered by. While there is one, folders start open
  /// whatever their state was.
  final String filter;

  /// Goes to the row of the first branch.
  final FocusNode? firstBranchFocus;

  /// [nodes] are the branches of one stack, in order, and drawn as its line.
  final bool isStack;

  /// Which local branch stands on which, and what to say of each.
  final BranchParents parents;
  final Map<String, StackMark> marks;

  /// Every node of the section, top to bottom, when several views share its
  /// [selection].
  final List<BranchTreeNode>? section;
  final ValueNotifier<BranchSelection>? selection;

  @override
  ConsumerState<BranchTreeView> createState() => _BranchTreeViewState();
}

class _BranchTreeViewState extends ConsumerState<BranchTreeView> {
  /// Folders closed while a filter shows.
  final Set<String> _collapsedInFilter = {};
  // Never disposed: a deletion can end after the view is gone, and clears it.
  final ValueNotifier<BranchSelection> _own = ValueNotifier(noBranchSelection);
  final FocusNode _focus = FocusNode(skipTraversal: true);
  String? _lastTapBranch;
  DateTime? _lastTapAt;
  List<String> _pinned = const [];

  ValueNotifier<BranchSelection> get _selection => widget.selection ?? _own;

  @override
  void didUpdateWidget(BranchTreeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) _collapsedInFilter.clear();
    if (oldWidget.repo.id != widget.repo.id) _own.value = noBranchSelection;
  }

  String _keyOf(BranchTreeNode node) =>
      '${widget.repo.id.value}/${node.fullPath}';

  bool _isCollapsed(BranchTreeNode node) => widget.filter.isEmpty
      ? ref.read(drawerToggledProvider).contains(_keyOf(node))
      : _collapsedInFilter.contains(node.fullPath);

  void _toggleFolder(BranchTreeNode node) {
    if (widget.filter.isEmpty) {
      toggleDrawerItem(ref, _keyOf(node));
      return;
    }
    setState(() {
      if (!_collapsedInFilter.add(node.fullPath)) {
        _collapsedInFilter.remove(node.fullPath);
      }
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Watch hidden refs + pinned branches so the tree re-renders on change.
    ref
      ..watch(hiddenRefsProvider(widget.repo.id))
      ..watch(branchesProvider(widget.repo))
      ..watch(drawerToggledProvider);
    _pinned = ref.watch(
      appSettingsProvider.select(
        (s) => s.pinnedBranches[widget.repo.id.value] ?? const [],
      ),
    );
    final rows = _visibleRows(widget.nodes);
    final firstBranch = rows.indexWhere((row) => row.$1.children.isEmpty);
    return Focus(
      focusNode: _focus,
      // A Semantics box cannot hold a sliver.
      includeSemantics: false,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.escape &&
            _selection.value.names.isNotEmpty) {
          _selection.value = noBranchSelection;
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.delete &&
            _selection.value.names.isNotEmpty) {
          unawaited(_deleteBranches(_selectedBranches()));
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: ValueListenableBuilder(
        valueListenable: _selection,
        builder: (context, _, _) => SidebarRows(
          count: rows.length,
          row: (context, i) => _renderNode(
            rows[i].$1,
            rows[i].$2,
            focusNode: i == firstBranch ? widget.firstBranchFocus : null,
            before: i == 0 ? null : rows[i - 1].$1.branch?.name,
            isLast: i == rows.length - 1,
          ),
        ),
      ),
    );
  }

  /// Those of [nodes] on screen with their depth, top to bottom.
  List<(BranchTreeNode, int)> _visibleRows(List<BranchTreeNode> nodes) {
    final rows = <(BranchTreeNode, int)>[];
    void visit(BranchTreeNode node, int depth) {
      rows.add((node, depth));
      if (!_isCollapsed(node)) {
        for (final child in node.children) {
          visit(child, depth + 1);
        }
      }
    }

    for (final node in nodes) {
      visit(node, widget.depth);
    }
    return rows;
  }

  /// The branches on screen in the whole section.
  List<Branch> _visibleBranches() => [
    for (final (node, _) in _visibleRows(widget.section ?? widget.nodes))
      ?node.branch,
  ];

  List<Branch> _selectedBranches() => [
    for (final branch in _visibleBranches())
      if (_selection.value.names.contains(branch.fullName)) branch,
  ];

  void _select(Branch branch) {
    final keyboard = HardwareKeyboard.instance;
    final toggle = keyboard.isControlPressed || keyboard.isMetaPressed;
    final shift = keyboard.isShiftPressed;
    final (:names, :anchor) = _selection.value;
    if (shift && anchor != null) {
      final visible = _visibleBranches();
      final start = visible.indexWhere((b) => b.fullName == anchor);
      final end = visible.indexWhere((b) => b.fullName == branch.fullName);
      if (start >= 0 && end >= 0) {
        _selection.value = (
          names: {
            for (final b in visible.sublist(
              start < end ? start : end,
              (start > end ? start : end) + 1,
            ))
              b.fullName,
          },
          anchor: anchor,
        );
      }
    } else {
      final name = branch.fullName;
      _selection.value = (
        names: {
          if (toggle) ...names.where((other) => other != name),
          if (toggle && !names.contains(name)) name,
        },
        anchor: name,
      );
    }
  }

  void _activate(Branch branch) {
    _select(branch);
    if (branch.tipSha != null) revealCommit(ref, widget.repo, branch.tipSha!);
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      _lastTapBranch = null;
      _lastTapAt = null;
      return;
    }
    final now = DateTime.now();
    final doubleTap =
        _lastTapBranch == branch.fullName &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 350);
    _lastTapBranch = branch.fullName;
    _lastTapAt = now;
    if (doubleTap && !branch.isCurrent) {
      // The checkout refreshes the sidebar through the runner; no extra
      // invalidation here.
      unawaited(
        checkoutRef(
          context: context,
          ref: ref,
          repo: widget.repo,
          name: branch.name,
          isRemote: branch.isRemote,
        ),
      );
    }
  }

  Future<void> _deleteBranches(List<Branch> branches) async {
    if (branches.isEmpty) return;
    final selection = _selection;
    final all = await ref.read(branchesProvider(widget.repo).future);
    if (!mounted) return;
    await DeleteBranchesDialog.show(
      context,
      repo: widget.repo,
      branches: branches,
      allBranches: all,
    );
    selection.value = noBranchSelection;
  }

  Future<void> _handleContextMenu(
    BuildContext context,
    BranchTreeNode n,
    Offset globalPos,
  ) async {
    final branch = n.branch;
    if (branch == null) {
      final branches = <Branch>[];
      void visit(BranchTreeNode child) {
        if (child.branch case final b?) branches.add(b);
        child.children.forEach(visit);
      }

      visit(n);
      if (branches.isEmpty) return;
      final repo = widget.repo;
      final selected = await AppContextMenu.show<String>(
        context,
        globalPosition: globalPos,
        entries: [
          const AppMenuItem(
            value: 'hide',
            label: 'Hide all in this folder',
            icon: Icons.visibility_off_outlined,
          ),
          const AppMenuItem(
            value: 'only',
            label: 'Show only this folder',
            icon: Icons.visibility_outlined,
          ),
          if (ref.read(hiddenRefsProvider(repo.id)).isNotEmpty)
            const AppMenuItem(
              value: 'all',
              label: 'Show all branches',
              icon: Icons.visibility_outlined,
            ),
          const AppMenuDivider(),
          AppMenuItem(
            value: 'delete_all',
            label: 'Delete all branches in ${n.fullPath}/…',
            icon: Icons.delete_outline,
            danger: true,
          ),
        ],
      );
      if (!context.mounted || widget.repo != repo || selected == null) return;
      if (selected == 'delete_all') {
        await _deleteBranches(branches);
      } else if (selected == 'all') {
        ref.read(hiddenRefsProvider(repo.id).notifier).showAll();
      } else {
        final all = ref.read(branchesProvider(repo)).value;
        if (all == null) return;
        final root = branches.first.isRemote ? 'refs/remotes' : 'refs/heads';
        final prefix = '$root/${n.fullPath}/';
        final members = all.where((b) => b.fullName.startsWith(prefix));
        if (members.isEmpty) return;
        final visibility = ref.read(hiddenRefsProvider(repo.id).notifier);
        if (selected == 'hide') {
          visibility.hide(members, all);
        } else if (selected == 'only') {
          visibility.showOnly(prefix, all);
        }
      }
      return;
    }
    final branchName = branch.name;
    // Merge/rebase only make sense when the right-clicked branch isn't the
    // one already checked out. Local renaming applies to local branches only.
    final isCurrent = branch.isCurrent;
    final isLocal = !branch.isRemote;

    final chosen = _selectedBranches();
    final toDelete = chosen.contains(branch) ? chosen : [branch];

    final entries = <AppContextMenuEntry<String>>[
      if (!isCurrent)
        AppMenuItem(
          value: 'checkout',
          label: isLocal ? 'Checkout' : 'Checkout as local branch',
          icon: Icons.swap_horiz,
        ),
      const AppMenuItem(
        value: 'join',
        label: 'Merge or move…',
        icon: Icons.merge_type,
      ),
      if (!isCurrent) ...const [
        AppMenuItem(
          value: 'merge',
          label: 'Merge into current',
          icon: Icons.call_merge,
        ),
        AppMenuItem(
          value: 'rebase',
          label: 'Rebase current onto this',
          icon: Icons.compare_arrows,
        ),
        AppMenuItem(
          value: 'interactive_rebase',
          label: 'Interactive rebase onto this…',
          icon: Icons.playlist_play,
        ),
        AppMenuItem(
          value: 'compare_current',
          label: 'Compare with current…',
          icon: Icons.compare,
        ),
        AppMenuDivider(),
      ],
      const AppMenuItem(
        value: 'compare_with',
        label: 'Compare with…',
        icon: Icons.compare_arrows,
      ),
      const AppMenuDivider(),
      if (isLocal) ...[
        ...stackMenu(widget.parents, branchName),
        const AppMenuDivider(),
      ],
      if (isLocal) ...const [
        AppMenuItem(
          value: 'rename',
          label: 'Rename…',
          icon: Icons.drive_file_rename_outline,
        ),
        AppMenuItem(
          value: 'upstream',
          label: 'Set upstream…',
          icon: Icons.link,
        ),
        AppMenuDivider(),
      ],
      AppMenuItem(
        value: 'delete',
        label: toDelete.length > 1
            ? 'Delete ${toDelete.length} branches…'
            : 'Delete…',
        icon: Icons.delete_outline,
        danger: true,
      ),
    ];

    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPos,
      entries: prioritizeMenu(entries, [
        if (!isCurrent) 'checkout',
        'join',
        if (isCurrent) ...[
          'compare_with',
          'stack_update',
          'rename',
        ] else ...[
          'merge',
          'compare_current',
        ],
      ]),
    );

    if (selected == null || !context.mounted) return;
    final actions = ref.read(gitActionsControllerProvider);
    if (selected.startsWith('stack_')) {
      return runStackMenu(context, ref, widget.repo, branchName, selected);
    }

    switch (selected) {
      case 'checkout':
        await checkoutRef(
          context: context,
          ref: ref,
          repo: widget.repo,
          name: branchName,
          isRemote: branch.isRemote,
        );

      case 'join':
        await openBranchPreview(ref, widget.repo, source: endOf(branch));

      case 'merge':
        await openBranchPreview(
          ref,
          widget.repo,
          source: endOf(branch),
          action: PreviewAction.merge,
        );

      case 'rebase':
        await openBranchPreview(
          ref,
          widget.repo,
          target: endOf(branch),
          action: PreviewAction.rebase,
        );

      case 'interactive_rebase':
        final tip = branch.tipSha;
        if (tip == null || !context.mounted) return;
        final repo = widget.repo;
        final plan = await InteractiveRebaseDialog.show(
          context,
          repo: repo,
          onto: tip,
        );
        if (plan == null) return;
        await actions.interactiveRebase(repo, plan.start, plan.entries);

      case 'compare_current':
        final tip = branch.tipSha;
        if (tip == null) return;
        final locals = await ref.read(
          localBranchesProvider(widget.repo).future,
        );
        final currents = locals.where((b) => b.isCurrent && b.tipSha != null);
        if (currents.isEmpty || !context.mounted) return;
        await CompareRefsDialog.show(
          context,
          repo: widget.repo,
          from: currents.first,
          to: branch,
        );

      case 'compare_with':
        if (branch.tipSha == null) return;
        final all = await ref.read(branchesProvider(widget.repo).future);
        final candidates = {
          for (final b in all)
            if (b.fullName != branch.fullName && b.tipSha != null) b.name: b,
        };
        if (!context.mounted) return;
        final picked = await showDialog<String>(
          context: context,
          builder: (_) => BranchPickerDialog(
            title: 'Compare "$branchName" with…',
            branches: candidates.keys.toList(),
          ),
        );
        final other = candidates[picked];
        if (other == null || !context.mounted) return;
        await CompareRefsDialog.show(
          context,
          repo: widget.repo,
          from: branch,
          to: other,
        );

      case 'rename':
        await BranchRenameDialog.show(context, widget.repo, branchName);

      case 'delete':
        await _deleteBranches(toDelete);

      case 'upstream':
        final repo = widget.repo;
        final SidebarData data;
        try {
          data = await ref.read(sidebarDataProvider(repo).future);
        } on Object catch (error) {
          if (context.mounted) {
            ref.read(actionFeedbackProvider).showActionFailure(
              errorSentence(error),
              repo: repo,
            );
          }
          return;
        }
        if (!context.mounted || !isOnScreen(context, repo)) return;
        final matches = <String>[];
        final others = <String>[];
        String? current;
        for (final remote in data.remotes) {
          for (final b in remote.branches) {
            if (b.fullName == branch.upstreamFullName) current = b.name;
            if (b.name == '${remote.name}/$branchName') {
              matches.add(b.name);
            } else {
              others.add(b.name);
            }
          }
        }
        final choices = [...matches, ...others];
        final upstream = await showDialog<String>(
          context: context,
          builder: (_) => BranchPickerDialog(
            title: 'Set upstream for "$branchName"',
            branches: choices,
            initial: matches.firstOrNull,
            currentUpstream: current,
            confirmLabel: 'Set upstream',
            message: choices.isNotEmpty
                ? null
                : data.remotes.isEmpty
                ? 'Add a remote, then push this branch.'
                : 'Push this branch first, or fetch the remote branches.',
          ),
        );
        if (upstream == null ||
            !context.mounted ||
            !isOnScreen(context, repo)) {
          return;
        }
        await actions.setUpstream(repo, branchName, upstream);
    }
  }

  Widget _renderNode(
    BranchTreeNode n,
    int depth, {
    required String? before,
    required bool isLast,
    FocusNode? focusNode,
  }) {
    // Base indent puts a top-level row one step inside its section header;
    // each further level nests one more step. See sidebar_shared.dart.
    final indent = kSidebarRowGlyphIndent + depth * kSidebarIndentStep;
    if (n.children.isEmpty) {
      final branch = n.branch;
      final current = branch?.isCurrent ?? false;
      final fullName = branch?.fullName;
      final mark = branch == null || branch.isRemote
          ? null
          : widget.marks[branch.name];
      final isHidden =
          fullName != null &&
          ref.read(hiddenRefsProvider(widget.repo.id)).contains(fullName);
      return Opacity(
        opacity: isHidden ? 0.5 : 1.0,
        child: AppInteractiveSurface(
          height: AppSpacing.of(context).listRowHeight,
          focusNode: focusNode,
          focusOnTap: true,
          selected: _selection.value.names.contains(fullName),
          onSecondaryTapDown: (details) => _handleContextMenu(
            context,
            n,
            details.globalPosition,
          ),
          onTap: branch == null ? null : () => _activate(branch),
          tooltip: mark?.words,
          child: (context, visual) => Padding(
            // Leaf rows share the same column as a sibling folder's chevron
            // at this depth (a bullet-list hierarchy), so folderless branches
            // line up with folders instead of sitting a step deeper.
            // The surface's 1 px border already insets the content; take it
            // out of the padding so labels stay on the sidebar column.
            padding: EdgeInsets.only(
              left: indent - 1,
              right: 5,
              top: 2,
              bottom: 2,
            ),
            child: Row(
              children: [
                SizedBox(
                  // Match the folder chevron width so leaf names align with
                  // folder names too.
                  width: kSidebarGlyphColumnWidth,
                  child: widget.isStack
                      ? Semantics(
                          label: current ? 'Current branch' : null,
                          child: StackSegment(isLast: isLast, filled: current),
                        )
                      : current
                      ? Icon(
                          Icons.check,
                          semanticLabel: 'Current branch',
                          size: AppTypography.of(context).caption.fontSize,
                          color: AppPalette.of(context).onAdded,
                        )
                      : null,
                ),
                const SizedBox(width: kSidebarGlyphGap),
                if (widget.isStack)
                  Padding(
                    padding: const EdgeInsets.only(right: kSidebarGlyphGap),
                    child: Text(
                      '${mark?.step ?? ''}',
                      style: AppTypography.of(context).bodyStrong.copyWith(
                        color: AppPalette.of(context).fg2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    // Two branches can stand on the same one.
                    widget.isStack && before != null && mark?.parent != before
                        ? '${n.name}, on ${mark?.parent}'
                        : n.name,
                    overflow: TextOverflow.ellipsis,
                    style: current
                        ? AppTypography.of(context).bodyStrong.copyWith(
                            color: AppPalette.of(context).onAdded,
                          )
                        : AppTypography.of(
                            context,
                          ).body.copyWith(color: visual.foreground),
                  ),
                ),
                if (mark != null && mark.isBehind)
                  Padding(
                    padding: const EdgeInsets.only(left: kSidebarGlyphGap),
                    child: Text(
                      mark.behindWords,
                      style: AppTypography.of(
                        context,
                      ).meta.copyWith(color: AppPalette.of(context).fg2),
                    ),
                  ),
                if (branch != null &&
                    !branch.isRemote &&
                    branch.upstreamFullName == null &&
                    branch.tipSha != null)
                  Consumer(
                    builder: (context, ref, _) {
                      final tips = ref
                          .watch(_unpublished(widget.repo))
                          .asData
                          ?.value;
                      if (tips == null ||
                          !tips.contains(branch.tipSha!.value)) {
                        return const SizedBox.shrink();
                      }
                      const words = 'Only on this computer';
                      return Tooltip(
                        message: words,
                        excludeFromSemantics: true,
                        child: Icon(
                          Icons.computer_outlined,
                          semanticLabel: words,
                          size: AppSpacing.of(context).compactIconSize,
                          color: AppPalette.of(context).fg2,
                        ),
                      );
                    },
                  ),
                // Ahead/behind badge for local branches with an upstream.
                if (branch != null && !branch.isRemote)
                  Consumer(
                    builder: (context, ref, _) {
                      final div = ref
                          .watch(branchDivergenceProvider(widget.repo))
                          .value?[branch.name];
                      return DivergenceBadge(
                        ahead: div?.ahead ?? 0,
                        behind: div?.behind ?? 0,
                      );
                    },
                  ),
                // Pin (favourite) star for local branches — always shown,
                // faint when off; click toggles the Pinned section.
                if (branch != null && !branch.isRemote && fullName != null)
                  AppIconButton(
                    tooltip: _pinned.contains(fullName)
                        ? 'Unpin ${n.name}'
                        : 'Pin ${n.name}',
                    icon: _pinned.contains(fullName)
                        ? Icons.star
                        : Icons.star_border,
                    color: _pinned.contains(fullName)
                        ? AppPalette.of(context).accentTag
                        : null,
                    size: AppSpacing.of(context).compactControlHeight,
                    iconSize: AppSpacing.of(context).compactIconSize,
                    onPressed: () => ref
                        .read(appSettingsProvider.notifier)
                        .togglePinnedBranch(
                          widget.repo.id.value,
                          fullName,
                        ),
                  ),
                // Visibility eye icon — always visible, click toggles.
                if (fullName != null)
                  AppIconButton(
                    tooltip: isHidden
                        ? 'Show ${n.name} in the graph'
                        : 'Hide ${n.name} from the graph',
                    icon: isHidden ? Icons.visibility_off : Icons.visibility,
                    size: AppSpacing.of(context).compactControlHeight,
                    iconSize: AppSpacing.of(context).compactIconSize,
                    onPressed: () {
                      final visibility = ref.read(
                        hiddenRefsProvider(widget.repo.id).notifier,
                      );
                      if (isHidden) {
                        visibility.toggle(fullName);
                      } else {
                        visibility.hide(
                          [branch!],
                          ref.read(branchesProvider(widget.repo)).value ??
                              const [],
                        );
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      );
    }
    final open = !_isCollapsed(n);
    return AppInteractiveSurface(
      height: AppSpacing.of(context).listRowHeight,
      focusOnTap: true,
      onSecondaryTapDown: (details) => _handleContextMenu(
        context,
        n,
        details.globalPosition,
      ),
      onTap: () => _toggleFolder(n),
      child: (context, visual) => Padding(
        // The surface's 1 px border already insets the content; take it
        // out of the padding so labels stay on the sidebar column.
        padding: EdgeInsets.only(
          left: indent - 1,
          right: 11,
          top: 2,
          bottom: 2,
        ),
        child: Row(
          children: [
            Icon(
              open ? Icons.expand_more : Icons.chevron_right,
              size: kSidebarGlyphColumnWidth,
              color: AppPalette.of(context).fg3,
            ),
            const SizedBox(width: kSidebarGlyphGap),
            Expanded(
              child: Text(
                n.name,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: visual.foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
