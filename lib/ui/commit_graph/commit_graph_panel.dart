import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_graph/graph_pages.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/opened_commit.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/commit_graph/bisect_banner.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/graph_skeleton.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/interactive_rebase_dialog.dart';
import 'package:gitopen/ui/dialogs/merge_dialog.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class CommitGraphPanel extends ConsumerStatefulWidget {
  const CommitGraphPanel({required this.repo, super.key});
  final RepoLocation repo;

  @override
  ConsumerState<CommitGraphPanel> createState() => _CommitGraphPanelState();
}

class _CommitGraphPanelState extends ConsumerState<CommitGraphPanel> {
  final ScrollController _controller = ScrollController();
  final GlobalKey<GraphMapState> _map = GlobalKey();

  /// The rows are one stop of the Tab key: the list has the focus, and shows
  /// it on the current row.
  final FocusNode _rowsFocus = FocusNode(debugLabel: 'commits');
  bool _focused = false;

  /// The focus did not come from a click, so it shows.
  bool _byKeys = true;

  /// The current row while no commit is selected.
  int _firstRow = 0;

  /// What is open was opened with the pointer, and its row stays under it.
  bool _keepRowStill = false;

  /// A key is held down: the commits only pass by, and none is read.
  bool _skimming = false;

  /// The height of the opened commit while its edge is dragged.
  double? _draggedHeight;

  List<CommitNode> _nodes = const [];
  final Map<CommitSha, int> _found = {};

  /// Read by the relative times only: a tick redraws them and not the rows.
  final ValueNotifier<DateTime> _now = ValueNotifier(DateTime.now());
  late final Timer _minutes;

  /// The reveal request being looked for in older commits.
  CommitSha? _revealing;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_maybeLoadMore);
    _rowsFocus.addListener(_onFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) => _selectOpened());
    _minutes = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _now.value = DateTime.now(),
    );
  }

  /// Grows the loaded window by a page when the user scrolls near the bottom,
  /// unless a load is already in flight or there is nothing more to fetch. Only
  /// [scrolled] gives back rows not in use any more: a new layout may be the
  /// rows of a reveal request, not scrolled to yet.
  void _maybeLoadMore({bool scrolled = true}) {
    if (!_controller.hasClients) return;
    final graph = commitGraphDataProvider(widget.repo);
    final async = ref.read(graph);
    final data = async.value;
    if (data == null || async.isLoading) return;
    final pos = _controller.position;
    final map = _map.currentState;
    if (map == null) return;
    final rows = map.rows.rowsAbove(pos.pixels + pos.viewportDimension + 800);
    final wanted = math.max(1, (rows / graphPageSize).ceil()) * graphPageSize;
    if (!scrolled && wanted <= data.nodes.length) return;
    ref.read(graphPagesProvider(widget.repo)).rowsInUse = wanted;
    if (!data.hasMore || wanted <= data.nodes.length) return;
    final limit = ref.read(graphLimitProvider(widget.repo).notifier);
    if (limit.state == wanted) {
      ref.invalidate(graph);
    } else {
      limit.state = wanted;
    }
  }

  @override
  void dispose() {
    _minutes.cancel();
    _now.dispose();
    _controller.dispose();
    _rowsFocus.dispose();
    super.dispose();
  }

  /// Shows the commit of a reveal request, first reading the older commits
  /// down to it. The request stays until this either shows it or says why not.
  Future<void> _reveal(CommitSha sha) async {
    if (!mounted || ref.read(scrollRequestProvider) != sha) return;
    final repo = widget.repo;
    final graph = commitGraphDataProvider(repo);
    final data = ref.read(graph).value;
    if (data == null) return;
    final index = data.nodes.indexWhere((n) => n.commit.sha == sha);
    if (index >= 0) {
      final map = _map.currentState;
      if (map == null || !_controller.hasClients) return;
      ref.read(scrollRequestProvider.notifier).state = null;
      final opened = ref.read(openedCommitProvider(repo.id));
      if (opened == null || opened == sha) {
        map.show(index);
      } else {
        _open(sha, still: false);
      }
      return;
    }
    final feedback = ref.read(actionFeedbackProvider);
    if (!ref.read(commitSearchProvider(repo.id)).isEmpty) {
      ref.read(commitSearchTextProvider(repo.id).notifier).state = '';
      feedback.showActionSuccess('Search cleared to show ${sha.short()}');
      return;
    }
    var failure = 'No visible branch or tag contains commit ${sha.short()}.';
    if (data.hasMore) {
      _revealing = sha;
      try {
        final found = await ref
            .read(graphPagesProvider(repo))
            .loadUntil(ref.read(gitReadOperationsProvider), repo, sha);
        if (!mounted) return;
        if (found) {
          ref.invalidate(graph);
          return;
        }
      } on GraphReadReplaced {
        return;
      } on GitReadException catch (error) {
        failure = error.message;
      } on TimeoutException {
        failure = 'git log took too long to reach ${sha.short()}.';
      } finally {
        _revealing = null;
      }
    }
    if (!mounted || ref.read(scrollRequestProvider) != sha) return;
    ref.read(scrollRequestProvider.notifier).state = null;
    feedback.showActionFailure(failure, label: 'Could not show the commit');
  }

  /// The row of [sha], or -1.
  int _rowOf(CommitSha? sha) => sha == null
      ? -1
      : _found[sha] ??= _nodes.indexWhere((n) => n.commit.sha == sha);

  /// The row the keys act from.
  int get _current {
    final selected = _rowOf(ref.read(selectedCommitShaProvider));
    return selected >= 0 ? selected : math.min(_firstRow, _nodes.length - 1);
  }

  void _onFocus() {
    final focused = _rowsFocus.hasPrimaryFocus;
    if (!_rowsFocus.hasFocus) _skimming = false;
    if (focused == _focused || !mounted) return;
    setState(() {
      _focused = focused;
      if (focused) {
        _firstRow = _map.currentState?.firstRow ?? 0;
      } else {
        _byKeys = true;
      }
    });
    // The Tab key can come back to a row out of view.
    if (focused && _byKeys && _nodes.isNotEmpty) {
      _map.currentState?.show(_current, near: true);
    }
  }

  /// A repository comes back with what was open in it.
  void _selectOpened() {
    if (!mounted) return;
    final opened = ref.read(openedCommitProvider(widget.repo.id));
    if (opened == null || ref.read(selectedCommitShaProvider) != null) return;
    ref.read(selectedCommitShaProvider.notifier).state = opened;
  }

  /// Selects a commit, and moves there what is open.
  void _select(CommitSha sha, {required bool still}) {
    if (ref.read(openedCommitProvider(widget.repo.id)) != null) {
      _open(sha, still: still);
    } else {
      ref.read(selectedCommitShaProvider.notifier).state = sha;
    }
  }

  void _open(CommitSha sha, {required bool still}) {
    _keepRowStill = still;
    ref.read(selectedCommitShaProvider.notifier).state = sha;
    _setOpened(sha);
  }

  void _setOpened(CommitSha? sha) {
    // What had the focus in the commit open until now goes away with it.
    if (_rowsFocus.hasFocus) _rowsFocus.requestFocus();
    ref.read(openedCommitProvider(widget.repo.id).notifier).state = sha;
  }

  void _toggle(CommitSha sha, {required bool still}) {
    if (ref.read(openedCommitProvider(widget.repo.id)) == sha) {
      _keepRowStill = still;
      _setOpened(null);
    } else {
      _open(sha, still: still);
    }
  }

  /// A click acts on the row and leaves the keys there.
  void _click(VoidCallback act) {
    setState(() => _byKeys = false);
    _rowsFocus.requestFocus();
    act();
  }

  static bool _isInOpened(FocusNode node) =>
      node.context!.findAncestorWidgetOfExactType<OpenedCommit>() != null;

  /// The signs of the current row, which the Tab key leaves out.
  List<FocusNode> _signs() {
    final place = _map.currentState!.placeOf(_current);
    return [
      for (final node in _rowsFocus.descendants)
        if (node.canRequestFocus &&
            node.context != null &&
            !_isInOpened(node) &&
            place.contains(node.rect.center))
          node,
    ]..sort((a, b) => a.rect.left.compareTo(b.rect.left));
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) {
      if (_skimming) setState(() => _skimming = false);
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final focus = FocusManager.instance.primaryFocus;
    if (_nodes.isEmpty ||
        focus?.context == null ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        focus!.context!.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final onRows = focus == _rowsFocus;
    if (key == LogicalKeyboardKey.escape) {
      if (ref.read(openedCommitProvider(widget.repo.id)) != null) {
        _keepRowStill = false;
        _setOpened(null);
      } else if (!onRows) {
        _rowsFocus.requestFocus();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (!onRows && _isInOpened(focus)) return KeyEventResult.ignored;

    final current = _current;
    final page = math.max(1, _map.currentState!.rowsPerPage - 1);
    final to = switch (key) {
      LogicalKeyboardKey.arrowDown => current + 1,
      LogicalKeyboardKey.arrowUp => current - 1,
      LogicalKeyboardKey.pageDown => current + page,
      LogicalKeyboardKey.pageUp => current - page,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => _nodes.length - 1,
      _ => null,
    };
    if (to != null) {
      _rowsFocus.requestFocus();
      _go(to.clamp(0, _nodes.length - 1), held: event is KeyRepeatEvent);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowLeft) {
      final signs = _signs();
      final step = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      final sign = signs.indexOf(focus) + step;
      if (sign == -1) {
        _rowsFocus.requestFocus();
      } else if (sign >= 0 && sign < signs.length) {
        signs[sign].requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (!onRows || event is KeyRepeatEvent) return KeyEventResult.ignored;
    final commit = _nodes[current].commit;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      setState(() => _byKeys = true);
      _toggle(commit.sha, still: false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.contextMenu ||
        key == LogicalKeyboardKey.f10 && keyboard.isShiftPressed) {
      final place = _map.currentState!.placeOf(current);
      unawaited(
        _showCommitContextMenu(
          context,
          ref,
          commit,
          place.bottomLeft.translate(AppSpacing.of(context).xl, 0),
        ),
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Goes to a row from the keyboard.
  void _go(int row, {required bool held}) {
    setState(() {
      _byKeys = true;
      _skimming = held;
    });
    _select(_nodes[row].commit.sha, still: false);
    if (ref.read(openedCommitProvider(widget.repo.id)) == null) {
      _map.currentState!.show(row, near: true, instant: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    final async = ref.watch(commitGraphDataProvider(repo));
    final bisectAsync = ref.watch(bisectStateProvider(repo));
    final palette = AppPalette.of(context);

    // A scroll request from the sidebar or another panel may be older than
    // this panel, and waits for the commits on their way.
    final wanted = ref.watch(scrollRequestProvider);
    if (wanted != null &&
        wanted != _revealing &&
        async.hasValue &&
        !async.isLoading &&
        !async.hasError) {
      // Schedule after the current frame so the ListView has measured.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_reveal(wanted)),
      );
    }

    final searchActive = !ref
        .watch(
          commitSearchProvider(repo.id),
        )
        .isEmpty;

    return ColoredBox(
      color: palette.bg1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (bisectAsync.value case final state?)
            BisectBanner(
              state: state,
              onAction: _runBisectAction,
              onSelect: (sha) {
                ref.read(selectedCommitShaProvider.notifier).state = sha;
                ref.read(scrollRequestProvider.notifier).state = sha;
              },
            )
          else if (bisectAsync.hasError)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                'Bisect state: ${bisectAsync.error}',
                style: TextStyle(color: palette.accentErr),
              ),
            ),
          Expanded(
            child: SkeletonHandoff(
              skeleton: const GraphSkeleton(),
              child: async.when(
                skipLoadingOnReload: true,
                data: (data) {
                  if (data.nodes.isEmpty) {
                    return AppEmptyState(
                      icon: Icons.account_tree_outlined,
                      title: searchActive
                          ? 'No commits match the search'
                          : 'No commits in this repository',
                    );
                  }
                  if (!identical(data.nodes, _nodes)) {
                    _nodes = data.nodes;
                    _found.clear();
                  }
                  final selected = ref.watch(selectedCommitShaProvider);
                  final opened = ref.watch(openedCommitProvider(repo.id));
                  final openRow = _rowOf(opened);
                  if (opened != null && openRow < 0 && !async.isLoading) {
                    _closeLost(opened);
                  }
                  final height = opened == null ? 0.0 : _openHeight();
                  final current = _current;
                  return FocusTraversalGroup(
                    child: Focus(
                      focusNode: _rowsFocus,
                      includeSemantics: false,
                      onKeyEvent: _onKey,
                      // The end of the list also comes nearer when a commit
                      // closes.
                      child: NotificationListener<ScrollMetricsNotification>(
                        onNotification: (notification) {
                          if (notification.depth == 0) {
                            _maybeLoadMore(scrolled: false);
                          }
                          return false;
                        },
                        child: GraphMap(
                          key: _map,
                          controller: _controller,
                          nodes: data.nodes,
                          openIndex: openRow < 0 ? null : openRow,
                          openHeight: height,
                          openBuilder: (context) => _opened(opened!),
                          keepRowStill: _keepRowStill,
                          instant: _skimming,
                          maxLane: data.maxLane,
                          headSha: data.isDetached
                              ? ref.watch(
                                  repoStatusProvider(
                                    repo,
                                  ).select((s) => s.value?.headSha),
                                )
                              : data.headSha,
                          hasMore: data.hasMore,
                          rowBuilder: (context, i, layout) {
                            final node = data.nodes[i];
                            final refs =
                                data.refsBySha[node.commit.sha.value] ??
                                const [];
                            final bisect = bisectAsync.value;
                            final sha = node.commit.sha;
                            return CommitRow(
                              node: node,
                              layout: layout,
                              now: _now,
                              refs: refs,
                              bisectMarkers: bisect == null
                                  ? const []
                                  : [
                                      if (bisect.candidate == sha)
                                        BisectMarker.candidate,
                                      if (bisect.good.contains(sha))
                                        BisectMarker.good,
                                      if (bisect.bad == sha) BisectMarker.bad,
                                      if (bisect.firstBad == sha)
                                        BisectMarker.firstBad,
                                    ],
                              isSelected: selected == sha,
                              focused: _focused && i == current,
                              showFocus: _focused && _byKeys && i == current,
                              isOpen: opened == sha,
                              onTap: () =>
                                  _click(() => _toggle(sha, still: true)),
                              onSecondaryTap: (globalPos) =>
                                  _showCommitContextMenu(
                                    context,
                                    ref,
                                    node.commit,
                                    globalPos,
                                  ),
                              onRefTap: (r) =>
                                  _click(() => _select(sha, still: true)),
                              onRefDoubleTap: (r) async {
                                final ok = await checkoutRef(
                                  context: context,
                                  ref: ref,
                                  repo: widget.repo,
                                  name: r.name,
                                  isRemote: r.isRemote,
                                  isTag: r.isTag,
                                );
                                if (ok) {
                                  ref.invalidate(commitGraphDataProvider(repo));
                                }
                              },
                            );
                          },
                        ),
                      ),
                    ),
                  );
                },
                loading: () => null,
                error: (e, _) => AppErrorState(
                  message: 'Failed to load graph',
                  detail: '$e',
                  onRetry: () => ref.invalidate(commitGraphDataProvider(repo)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The opened commit is not in the history any more.
  void _closeLost(CommitSha sha) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final opened = openedCommitProvider(widget.repo.id);
        if (ref.read(opened) == sha) ref.read(opened.notifier).state = null;
      });

  double _openHeight() => math.max(
    OpenedCommit.minHeight,
    _draggedHeight ??
        ref.watch(appSettingsProvider.select((s) => s.openedCommitHeight)),
  );

  Widget _opened(CommitSha sha) => OpenedCommit(
    key: ValueKey(sha),
    repo: widget.repo,
    sha: sha,
    passingBy: _skimming,
    onResize: (height, {required done}) {
      final wanted = math.max(OpenedCommit.minHeight, height);
      setState(() => _draggedHeight = done ? null : wanted);
      if (!done) return;
      unawaited(
        ref.read(appSettingsProvider.notifier).setOpenedCommitHeight(wanted),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final row = _rowOf(sha);
        if (mounted && row >= 0) {
          _map.currentState?.show(row, near: true, instant: true);
        }
      });
    },
  );

  Future<void> _showCommitContextMenu(
    BuildContext context,
    WidgetRef ref,
    CommitInfo commit,
    Offset globalPos,
  ) async {
    final repo = widget.repo;
    final sha = commit.sha;
    final reads = ref.read(gitReadOperationsProvider);
    HistoryState? history;
    var canReplay = false;
    try {
      history = await reads.getHistory(repo);
      canReplay = await reads.canReplay(repo, sha, history);
    } on GitReadException {
      // Without a readable history the actions that rewrite it stay off.
    }
    final canUndoLastCommit =
        history?.head == sha && await _canUndoLastCommit(ref, repo, commit);
    final bisectRunning =
        await ref.read(repoStateProvider(repo).future) == InProgressOp.bisect;
    if (!context.mounted) return;
    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPos,
      entries: [
        const AppMenuItem(
          value: 'merge',
          label: 'Merge into current',
          icon: Icons.call_merge,
        ),
        AppMenuItem(
          value: 'rebase',
          label: 'Rebase current onto this',
          icon: Icons.compare_arrows,
          enabled: history != null,
        ),
        const AppMenuItem(
          value: 'interactive_rebase',
          label: 'Interactive rebase from here…',
          icon: Icons.format_list_numbered,
        ),
        if (canReplay) ...const [
          AppMenuItem(
            value: 'reword',
            label: 'Reword message…',
            icon: Icons.edit_note,
          ),
          AppMenuItem(
            value: 'edit_commit',
            label: 'Edit (amend) here',
            icon: Icons.build_outlined,
          ),
        ],
        AppMenuItem(
          value: 'bisect_start',
          label: 'Start bisect here…',
          icon: Icons.travel_explore,
          enabled: !bisectRunning,
        ),
        const AppMenuDivider(),
        const AppMenuItem(
          value: 'cherry_pick',
          label: 'Cherry-pick into current',
          icon: Icons.add_card_outlined,
        ),
        const AppMenuItem(
          value: 'revert',
          label: 'Revert this commit',
          icon: Icons.undo,
        ),
        const AppMenuDivider(),
        const AppMenuItem(
          value: 'branch_here',
          label: 'Create branch here…',
          icon: Icons.alt_route,
        ),
        const AppMenuItem(
          value: 'tag_here',
          label: 'Tag here…',
          icon: Icons.local_offer_outlined,
        ),
        const AppMenuDivider(),
        const AppMenuItem(
          value: 'copy_sha',
          label: 'Copy SHA',
          icon: Icons.copy,
        ),
        const AppMenuItem(
          value: 'copy_short_sha',
          label: 'Copy short SHA',
          icon: Icons.copy_outlined,
        ),
        const AppMenuDivider(),
        if (canUndoLastCommit) ...const [
          AppMenuItem(
            value: 'undo_last_commit',
            label: 'Undo last commit (soft reset)',
            icon: Icons.undo_outlined,
          ),
          AppMenuDivider(),
        ],
        AppMenuItem(
          value: 'reset_soft',
          label: 'Reset (soft)',
          icon: Icons.restore,
          enabled: history != null,
        ),
        AppMenuItem(
          value: 'reset_mixed',
          label: 'Reset (mixed)',
          icon: Icons.restore,
          enabled: history != null,
        ),
        AppMenuItem(
          value: 'reset_hard',
          label: 'Reset (hard)',
          icon: Icons.restore,
          danger: true,
          enabled: history != null,
        ),
      ],
    );

    if (selected == null || !context.mounted) return;
    // Opening another repository unmounts this panel under an open dialog;
    // the actions that rewrite history still have to say they did not run.
    final actions = ref.read(gitActionsControllerProvider);

    switch (selected) {
      case 'bisect_start':
        await _startBisect(context, sha);

      case 'merge':
        final current = await currentBranchName(ref, repo);
        if (!context.mounted) return;
        final strategy = await MergeDialog.show(
          context,
          repo: repo,
          sourceRef: sha.value,
          sourceLabel: sha.short(),
          targetRef: current ?? 'HEAD',
        );
        if (strategy == null || !context.mounted) return;
        await ref
            .read(gitActionsControllerProvider)
            .merge(repo, sha.value, strategy);

      case 'rebase':
        if (!context.mounted) return;
        final confirmed = await ConfirmDialog.show(
          context,
          title: 'Rebase current branch?',
          body:
              'This rewrites commits on the current branch onto '
              '${sha.short()}.',
          confirmLabel: 'Rebase',
        );
        if (!confirmed) return;
        await actions.rebase(repo, sha.value, history!);

      case 'interactive_rebase':
        if (!context.mounted) return;
        final plan = await InteractiveRebaseDialog.show(
          context,
          repo: repo,
          onto: sha,
        );
        if (plan == null) return;
        // On conflict the controller surfaces the snackbar and the
        // ConflictResolutionPanel / repoStateProvider flow takes over.
        await actions.interactiveRebase(repo, plan.start, plan.entries);

      case 'reword':
        final String? current;
        try {
          current = await ref
              .read(gitReadOperationsProvider)
              .getCommitFullMessage(repo, sha);
        } on GitReadException catch (error) {
          if (context.mounted) {
            ref.read(actionFeedbackProvider).showActionFailure(error.message);
          }
          return;
        }
        if (!context.mounted) return;
        if (current == null) {
          ref
              .read(actionFeedbackProvider)
              .showActionFailure(
                'Could not read the original commit message as UTF-8.',
              );
          return;
        }
        final message = await _promptMultiline(
          context,
          'Reword commit ${sha.short()}',
          label: 'Commit message',
          initial: current,
        );
        if (message == null || message.trim().isEmpty) return;
        await actions.rewordCommit(repo, sha, message.trim(), history!);

      case 'edit_commit':
        if (!context.mounted) return;
        final confirmed = await ConfirmDialog.show(
          context,
          title: 'Edit commit?',
          body:
              'This pauses a rebase at ${sha.short()} so you can amend it. '
              'Commits after it will be replayed when you continue. '
              'This rewrites history.',
          confirmLabel: 'Pause here',
        );
        if (!confirmed) return;
        await actions.editAtCommit(repo, sha, history!);

      case 'cherry_pick':
        await ref.read(gitActionsControllerProvider).cherryPick(repo, sha);

      case 'revert':
        await ref.read(gitActionsControllerProvider).revert(repo, sha);

      case 'branch_here':
        await BranchCreateDialog.show(context, repo, at: sha);

      case 'tag_here':
        if (!context.mounted) return;
        final req = await TagCreateDialog.show(context);
        if (req == null) return;
        if (!context.mounted) return;
        await ref
            .read(gitActionsControllerProvider)
            .createTag(repo, req.name, at: sha, message: req.message);

      case 'copy_sha':
        await Clipboard.setData(ClipboardData(text: sha.value));

      case 'copy_short_sha':
        await Clipboard.setData(ClipboardData(text: sha.short()));

      case 'undo_last_commit':
        await _undoLastCommit(context, actions, commit, history!);

      case 'reset_soft':
        await _doReset(context, actions, sha, ResetMode.soft, history!);

      case 'reset_mixed':
        await _doReset(context, actions, sha, ResetMode.mixed, history!);

      case 'reset_hard':
        await _doReset(context, actions, sha, ResetMode.hard, history!);
    }
  }

  Future<String?> _runBisectAction(BisectAction action) async {
    final service = ref.read(gitActionsServiceProvider);
    final repo = widget.repo;
    final run = await _refreshBisect(
      action.name,
      () => switch (action) {
        BisectAction.good => service.bisectGood(repo),
        BisectAction.bad => service.bisectBad(repo),
        BisectAction.skip => service.bisectSkip(repo),
        BisectAction.reset => service.bisectReset(repo),
      },
    );
    return run.status == ActionRunStatus.failed ? run.value?.message : null;
  }

  Future<ActionRun<ActionResult>> _refreshBisect(
    String key,
    Future<ActionResult> Function() action,
  ) async {
    final repo = widget.repo;
    final run = await ref
        .read(actionRunnerProvider)
        .runAndRefresh(
          key: 'bisect:$key',
          repo: repo,
          scopes: const {
            RefreshScope.repoState,
            RefreshScope.graph,
            RefreshScope.status,
          },
          action: () async {
            final result = await action();
            if (result.outcome == ActionOutcome.success) {
              ref.invalidate(bisectStateProvider(repo));
              await ref.read(bisectStateProvider(repo).future);
            }
            return result;
          },
          failed: (result) => result.outcome == ActionOutcome.failed,
        );
    // Both callers show a git failure inline (banner / start dialog), so no
    // toast here; a refresh failure is toasted by the runner.
    return run;
  }

  Future<void> _startBisect(BuildContext context, CommitSha bad) async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var busy = false;
        String? error;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final palette = AppPalette.of(ctx);
            return AppDialog(
              title: 'Start bisect at ${bad.short()}',
              subtitle: 'This commit is bad. Enter a known good commit or tag.',
              busy: busy,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: controller,
                    autofocus: true,
                    enabled: !busy,
                    decoration: appInputDecoration(
                      ctx,
                      label: 'Known good commit or tag',
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(error!, style: TextStyle(color: palette.accentErr)),
                  ],
                ],
              ),
              actions: [
                AppButton.secondary(
                  label: 'Cancel',
                  onPressed: busy ? null : () => Navigator.pop(ctx),
                ),
                AppButton.primary(
                  label: 'Start',
                  onPressed: busy
                      ? null
                      : () async {
                          final good = controller.text.trim();
                          if (good.isEmpty) {
                            setDialogState(
                              () => error = 'Enter a known good ref.',
                            );
                            return;
                          }
                          setDialogState(() {
                            busy = true;
                            error = null;
                          });
                          final run = await _refreshBisect(
                            'start',
                            () => ref
                                .read(gitActionsServiceProvider)
                                .bisectStart(widget.repo, bad.value, good),
                          );
                          if (!ctx.mounted) return;
                          if (run.status == ActionRunStatus.succeeded) {
                            Navigator.pop(ctx);
                          } else {
                            setDialogState(() {
                              busy = false;
                              error =
                                  run.value?.message ??
                                  'Could not start bisect.';
                            });
                          }
                        },
                ),
              ],
            );
          },
        );
      },
    );
    controller.dispose();
  }

  Future<bool> _canUndoLastCommit(
    WidgetRef ref,
    RepoLocation repo,
    CommitInfo commit,
  ) async {
    if (commit.parentShas.isEmpty) return false;
    final state = await ref.read(repoStateProvider(repo).future);
    if (state != InProgressOp.none) return false;
    final locals = await ref.read(localBranchesProvider(repo).future);
    return locals.any(
      (b) => b.isCurrent && b.tipSha == commit.sha,
    );
  }

  Future<void> _undoLastCommit(
    BuildContext context,
    GitActionsController actions,
    CommitInfo commit,
    HistoryState history,
  ) async {
    if (commit.parentShas.isEmpty) return;
    final repo = widget.repo;
    final parent = commit.parentShas.first;
    final confirmed = await ConfirmDialog.show(
      context,
      title: 'Undo last commit?',
      body:
          'This soft-resets HEAD from ${commit.sha.short()} to '
          '${parent.short()}. The commit will be removed from the current '
          'branch, with its changes kept staged.',
      confirmLabel: 'Undo commit',
    );
    if (!confirmed) return;
    await actions.reset(repo, parent, ResetMode.soft, history);
  }

  Future<void> _doReset(
    BuildContext context,
    GitActionsController actions,
    CommitSha sha,
    ResetMode mode,
    HistoryState history,
  ) async {
    final repo = widget.repo;
    if (mode == ResetMode.hard) {
      if (!context.mounted) return;
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Hard reset branch?',
        body: 'This discards all uncommitted changes and rewrites history.',
        confirmLabel: 'Reset',
        dangerous: true,
      );
      if (!confirmed) return;
    }
    await actions.reset(repo, sha, mode, history);
  }

  /// Single-field multiline prompt — used for commit messages.
  Future<String?> _promptMultiline(
    BuildContext context,
    String title, {
    required String label,
    String? initial,
  }) async {
    var text = initial ?? '';
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final palette = AppPalette.of(ctx);
        return AppDialog(
          title: title,
          width: 520,
          content: TextFormField(
            initialValue: text,
            onChanged: (value) => text = value,
            autofocus: true,
            minLines: 4,
            maxLines: 10,
            style: AppTypography.of(context).body.copyWith(color: palette.fg0),
            decoration: appInputDecoration(ctx, label: label),
          ),
          actions: [
            AppButton.secondary(
              label: 'Cancel',
              onPressed: () => Navigator.pop(ctx),
            ),
            AppButton.primary(
              label: 'OK',
              onPressed: () => Navigator.pop(ctx, text),
            ),
          ],
        );
      },
    );
  }
}
