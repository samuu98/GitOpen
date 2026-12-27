import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/branch_visibility_provider.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_graph/graph_pages.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/bisect_state.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/opened_commit.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/commit_graph/bisect_banner.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/conflict_in_line.dart';
import 'package:gitopen/ui/commit_graph/conflict_stop.dart';
import 'package:gitopen/ui/commit_graph/future_graph.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/graph_skeleton.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/commit_graph/stack_mark.dart';
import 'package:gitopen/ui/commit_graph/stack_push_band.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/compare_refs_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/interactive_rebase_dialog.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/published_warning.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/merge_preview/confirm_preview.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/merge_preview/sign_drag.dart';
import 'package:gitopen/ui/merge_preview/stack_card.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/toolbar_prompt.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';

class CommitGraphPanel extends ConsumerStatefulWidget {
  const CommitGraphPanel({
    required this.repo,
    super.key,
    this.inConflict = false,
  });
  final RepoLocation repo;

  /// Whether a file is in conflict: it is solved in the line.
  final bool inConflict;

  @override
  ConsumerState<CommitGraphPanel> createState() => _CommitGraphPanelState();
}

class _CommitGraphPanelState extends ConsumerState<CommitGraphPanel> {
  late final LastGraph _last = ref.read(lastGraphProvider(widget.repo));

  /// The repository was here before, and its list goes on from there.
  late final bool _returns = _last.data != null;
  late ScrollController _controller = _newController();
  ScrollController _newController() =>
      ScrollController(
          keepScrollOffset: false,
          initialScrollOffset: _last.offset,
          onAttach: (_) => _map.currentState?.placeRequest(),
        )
        ..addListener(_maybeLoadMore)
        ..addListener(() => _last.offset = _controller.offset);
  GlobalKey<GraphMapState> _map = GlobalKey();
  GlobalKey<SignDragLayerState> _drag = GlobalKey();
  late bool _revealOpen = _last.search.isEmpty;

  /// The rows are one stop of the Tab key: the list has the focus, and shows
  /// it on the current row.
  final FocusNode _rowsFocus = ListFocusNode(debugLabel: 'commits');
  bool _focused = false;

  /// The focus did not come from a click, so it shows.
  bool _byKeys = true;
  CommitSha? _menuSha;

  /// The current row while no commit is selected.
  int _firstRow = 0;

  /// What is open was opened with the pointer, and its row stays under it.
  bool _keepRowStill = false;

  /// A key is held down: the commits only pass by, and none is read.
  bool _skimming = false;

  /// The height of the opened commit while its edge is dragged.
  double? _draggedHeight;

  /// The opened commit when its row has no room for the whole title.
  CommitSha? _cutTitle;
  /// The last opened commit that was measured, and the height that shows it
  /// all.
  (CommitSha, double)? _fitted;

  List<CommitNode> _nodes = const [];
  (Object, double)? _searchWidth;
  final Map<CommitSha, int> _found = {};

  /// Read by the relative times only: a tick redraws them and not the rows.
  final ValueNotifier<DateTime> _now = ValueNotifier(DateTime.now());
  late final Timer _minutes;

  /// The rows built last, each with what it was built from.
  final Map<CommitSha, (Object, Widget)> _rows = {};

  /// What the preview makes of the graph, both in [_drawnFrom].
  FutureGraph? _future;
  (GraphData, BranchPreview)? _drawnFrom;

  /// The last signs with their stacks, and what they were made from.
  (
    Map<String, List<RefDecoration>>,
    Map<String, StackMark>,
    Map<String, List<RefDecoration>>,
  )?
  _marked;

  /// For each commit that comes or goes with a preview, the one whose place it
  /// takes.
  Map<CommitSha, CommitSha> _origins = const {};

  /// Where the list was before the preview moved it.
  double? _offsetBefore;

  /// The commits a confirmed preview became, each with the one drawn for it.
  Map<CommitSha, CommitSha> _landed = const {};
  CommitSha? _landedHead;
  GraphGhosts? _landedGhosts;
  List<CommitNode>? _landedIn;
  bool _confirming = false;

  /// The commit being prepared, while a conflict holds it back.
  final ConflictStop _stop = ConflictStop();

  /// The same widget every time, so that it is not built again with the rows.
  ConflictInLine? _conflict;
  ConflictInLine _conflictOf(RepoLocation repo) => _conflict?.repo == repo
      ? _conflict!
      : _conflict = ConflictInLine(repo: repo);

  /// The reveal request being looked for in older commits.
  ScrollRequest? _revealing;

  @override
  void initState() {
    super.initState();
    _rowsFocus.addListener(_onFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _selectOpened();
      _tellHeadLine(ref.read(commitGraphDataProvider(widget.repo)).value);
    });
    _minutes = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _now.value = DateTime.now(),
    );
  }

  /// A fresh map leaves the previous list's animated gaps and scroll anchors
  /// behind. Switch only when the results arrive, including an empty result.
  void _followSearch(GraphData data) {
    if (data.search == _last.search) return;
    final pages = ref.read(graphPagesProvider(widget.repo));
    if (_last.search.isEmpty) {
      _last.historyRows = pages.rowsInUse;
      _last.historyOffset = _controller.hasClients
          ? _controller.offset
          : _last.offset;
    }
    _last.search = data.search;
    pages.rowsInUse = data.search.isEmpty ? _last.historyRows : graphPageSize;
    _last.offset = data.search.isEmpty ? _last.historyOffset : 0;
    _revealOpen = false;
    final old = _controller;
    _controller = _newController();
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    _map = GlobalKey();
    _drag = GlobalKey();
    _firstRow = 0;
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
    if (data == null || async.isLoading || _future != null) return;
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
  Future<void> _reveal(ScrollRequest request) async {
    bool current() =>
        mounted &&
        widget.repo.id == request.repo &&
        ref.read(scrollRequestProvider) == request;
    if (!current() || request == _revealing) return;
    final sha = request.sha;
    final repo = widget.repo;
    final graph = commitGraphDataProvider(repo);
    final data = ref.read(graph).value;
    if (data == null) return;
    if (sha == stopSha) return _revealStop();
    final index = data.nodes.indexWhere((n) => n.commit.sha == sha);
    if (index >= 0) {
      final map = _map.currentState;
      if (map == null || !_controller.hasClients) return;
      ref.read(scrollRequestProvider.notifier).clear();
      final opened = ref.read(openedCommitProvider(repo.id));
      if (opened == null || opened == sha) {
        map.show(index, instant: true);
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
      _revealing = request;
      try {
        final found = await ref
            .read(graphPagesProvider(repo))
            .loadUntil(ref.read(gitReadOperationsProvider), repo, sha);
        if (!current()) return;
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
        if (_revealing == request) _revealing = null;
      }
    }
    if (!current()) return;
    ref.read(scrollRequestProvider.notifier).clear();
    feedback.showActionFailure(failure, label: 'Could not show the commit');
  }

  /// Gives the keys to the first result, when the search field asked for it.
  void _takeResults() {
    final repo = widget.repo;
    if (!mounted || ref.read(firstResultRequestProvider) != repo.id) return;
    final data = ref.read(commitGraphDataProvider(repo)).value;
    final any = data != null && data.nodes.isNotEmpty;
    if (any && _map.currentState == null) return;
    ref.read(firstResultRequestProvider.notifier).state = null;
    if (!any || ref.read(commitSearchProvider(repo.id)).isEmpty) return;
    _rowsFocus.requestFocus();
    _go(0, held: false);
  }

  /// The request waits here while the stop is not drawn yet.
  void _revealStop() {
    final search = ref.read(commitSearchTextProvider(widget.repo.id).notifier);
    if (search.state.isNotEmpty) {
      search.state = '';
      return;
    }
    if (_stop.isDrawn) {
      _map.currentState?.show(0, near: true, instant: true);
    } else if (widget.inConflict) {
      return;
    }
    ref.read(scrollRequestProvider.notifier).clear();
  }

  /// The results of a search have colours of their own.
  void _tellHeadLine(GraphData? graph) {
    final repo = widget.repo.id;
    if (graph == null || !ref.read(commitSearchProvider(repo)).isEmpty) return;
    for (final node in graph.nodes) {
      if (node.commit.sha != graph.headSha) continue;
      ref.read(headLineColorProvider(repo).notifier).state = node.color;
      return;
    }
  }

  /// The graph with the commit being prepared in it, or null when there is
  /// none.
  GraphData? _followStop(GraphData data, {required bool loading}) {
    if (!widget.inConflict && !_stop.isDrawn) return null;
    final repo = widget.repo;
    final wasDrawn = _stop.isDrawn;
    final shown = _stop.follow(
      data,
      ref.watch(stoppedCommitProvider(repo)),
      loading: loading,
      head: ref.watch(repoStatusProvider(repo)).value?.headSha,
    );
    if (shown != null) {
      if (!wasDrawn) {
        // A confirmed preview may have drawn the same commit.
        final previewed = _future?.data.headSha;
        _draw(null);
        _origins = {..._origins, stopSha: ?previewed};
        _landed = const {};
        // The keys go to the conflict, as when it is there from the start.
        if (_rowsFocus.hasPrimaryFocus) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _rowsFocus.unfocus();
          });
        }
      }
    } else if (_stop.landed case final made?) {
      _landed = {made: stopSha};
      _landedHead =
          data.headSha ?? ref.read(repoStatusProvider(repo)).value?.headSha;
      _landedIn = null;
      _origins = _landed;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // The stop was the current row.
        final selected = ref.read(selectedCommitShaProvider.notifier);
        if (_firstRow == 0) selected.state ??= made;
      });
    }
    return shown;
  }

  /// The graph to draw: the one of the repository, or the one a preview makes
  /// of it.
  GraphData _follow(GraphData data, BranchPreview? preview) {
    if (preview == null) {
      _draw(null);
      return data;
    }
    if (_drawnFrom case (
      final graph,
      final last,
    ) when identical(graph, data) && sameDrawing(last, preview)) {
      return _future?.data ?? data;
    }
    final before = _future;
    // The graph can refresh before the action reports failure or a conflict.
    if (_applying && before != null) return before.data;
    final pos = _controller.hasClients ? _controller.position : null;
    _draw(
      futureGraph(
        data,
        preview,
        rows: pos == null
            ? 0
            : ((pos.pixels + pos.viewportDimension) /
                      AppSpacing.of(context).graph.rowHeight)
                  .ceil(),
      ),
    );
    _drawnFrom = (data, preview);
    final future = _future;
    if (future == null) return data;
    _landed = const {};
    _landedGhosts = null;
    if (before == null || before.data.headSha != future.data.headSha) {
      final row = future.data.nodes.indexWhere(
        (n) => n.commit.sha == future.data.headSha,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || row < 0 || _future != future) return;
        _offsetBefore ??= _controller.offset;
        _map.currentState?.show(row, near: true, instant: true);
      });
    }
    return future.data;
  }

  void _draw(FutureGraph? future) {
    _drawnFrom = null;
    if (_future == null && future == null) return;
    _origins = {
      for (final MapEntry(key: ghost, value: old)
          in _future?.origins.entries ??
              const <MapEntry<CommitSha, CommitSha>>[])
        old: ghost,
      ...?future?.origins,
    };
    _future = future;
  }

  void _land(BranchPreview shown) {
    final future = _future;
    final repo = widget.repo;
    final data = ref.read(commitGraphDataProvider(repo)).asData?.value;
    final status = ref.read(repoStatusProvider(repo)).asData?.value;
    if (future == null ||
        data == null ||
        status == null ||
        status.hasConflicts ||
        status.headSha == null ||
        (shown.request.changed.isHead
            ? !status.isDetached || !data.isDetached
            : status.headSha != data.headSha ||
                  status.currentBranch != shown.request.changed.name) ||
        ref.read(repoStateProvider(repo)).asData?.value != InProgressOp.none ||
        shown.request.action != PreviewAction.merge &&
            shown.request.action != PreviewAction.rebase) {
      return;
    }
    final landed = future.landing(data, head: status.headSha);
    if (landed.isEmpty) return;
    _draw(null);
    _landed = landed;
    _landedHead = status.headSha;
    _landedIn = null;
    _origins = landed;
    ref.read(previewLandingProvider(repo.id).notifier).start();
    if (ref.read(openedCommitProvider(repo.id)) == null) {
      ref.read(selectedCommitShaProvider.notifier).state = status.headSha;
    }
  }

  /// The commits of the drawing on screen that are, or just were, a preview.
  GraphGhosts? _ghosts(GraphData shown) {
    if (_stop.ghosts ?? _future?.ghosts case final ghosts?) return ghosts;
    if (_landed.isEmpty) return null;
    final head = shown.isDetached
        ? ref.watch(repoStatusProvider(widget.repo)).value?.headSha
        : shown.headSha;
    if (head != _landedHead) {
      _landed = const {};
      _landedGhosts = null;
      _landedIn = null;
      return null;
    }
    if (!identical(_landedIn, shown.nodes)) {
      _landedIn = shown.nodes;
      _landedGhosts = GraphGhosts(
        shown.nodes,
        _landed.keys.toSet(),
        landed: true,
      );
    }
    return _landedGhosts;
  }

  /// What was confirmed is running.
  bool get _applying =>
      ref.read(openPreviewProvider(widget.repo.id))?.applying != null;

  void _closePreview() {
    if (_applying) return;
    ref.read(openPreviewProvider(widget.repo.id).notifier).close();
  }

  void _closeStack() =>
      ref.read(openStackProvider(widget.repo.id).notifier).close();

  Future<void> _updateStack(StackPlan plan) async {
    _closeStack();
    final actions = ref.read(gitActionsControllerProvider);
    final feedback = ref.read(actionFeedbackProvider);
    final result = await actions.updateStack(widget.repo, plan);
    if (result.outcome != ActionOutcome.success) return;
    feedback.showActionSuccess(
      'Moved ${namesOf(result.moved.keys.toList())}',
      operation: result.operationId,
    );
  }

  Future<void> _confirm(OpenPreview open, BranchPreview shown) async {
    if (_confirming) return;
    _confirming = true;
    try {
      await confirmPreview(
        context,
        ref,
        widget.repo,
        open,
        shown,
        onSuccess: () => _land(shown),
      );
    } finally {
      _confirming = false;
    }
  }

  void _onPreview(OpenPreview? before, OpenPreview? now) {
    if (now == null) {
      final offset = _offsetBefore;
      _offsetBefore = null;
      _byKeys = before?.chooses ?? false;
      final stopped = before?.applying != null && widget.inConflict;
      if (_rowsFocus.context != null && !stopped) _rowsFocus.requestFocus();
      if (before?.applying == null &&
          offset != null &&
          _controller.hasClients) {
        _controller.jumpTo(
          offset.clamp(0, _controller.position.maxScrollExtent),
        );
      }
    } else if (before == null) {
      // The results of a search have no lines to draw the future on.
      ref.read(commitSearchTextProvider(widget.repo.id).notifier).state = '';
    }
  }

  void _dropped(PreviewAction action, DragPlace dragged, DragPlace on) {
    if (widget.inConflict) {
      ref
          .read(actionFeedbackProvider)
          .showActionFailure('Solve the files in conflict first.');
      return;
    }
    ref
        .read(openPreviewProvider(widget.repo.id).notifier)
        .open(
          PreviewRequest(action: action, source: dragged.end, target: on.end),
        );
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
    // A preview shows no focus on the rows, and none is current.
    if (_future != null) {
      _focused = focused;
      return;
    }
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
      _map.currentState?.show(_current, near: true, instant: true);
    }
  }

  /// A repository comes back with what was open in it.
  void _selectOpened() {
    if (!mounted) return;
    final opened = ref.read(openedCommitProvider(widget.repo.id));
    if (opened == null || ref.read(selectedCommitShaProvider) != null) return;
    ref.read(selectedCommitShaProvider.notifier).state = opened;
  }

  /// The commit being prepared is no commit that the rest of the window could
  /// show: it is current while none is selected.
  void _selectStop() {
    _firstRow = 0;
    if (ref.read(openedCommitProvider(widget.repo.id)) != null) {
      _keepRowStill = false;
      _setOpened(null);
    }
    ref.read(selectedCommitShaProvider.notifier).state = null;
  }

  /// Selects a commit, and moves there what is open.
  void _select(CommitSha sha, {required bool still}) {
    if (sha == stopSha) return _selectStop();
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
    if (sha == stopSha) return _selectStop();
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

  static bool _isInConflict(FocusNode node) =>
      node.context!.findAncestorWidgetOfExactType<ConflictInLine>() != null;

  /// The signs of the current row, which the Tab key leaves out.
  List<FocusNode> _signs() {
    final place = _map.currentState!.placeOf(_current);
    return [
      for (final node in _rowsFocus.descendants)
        if (node.canRequestFocus &&
            node.context != null &&
            !_isInOpened(node) &&
            !_isInConflict(node) &&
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
    final hasStack = ref.read(openStackProvider(widget.repo.id)) != null;
    if (hasStack || ref.read(openPreviewProvider(widget.repo.id)) != null) {
      if (event.logicalKey != LogicalKeyboardKey.escape) {
        return KeyEventResult.ignored;
      }
      hasStack ? _closeStack() : _closePreview();
      return KeyEventResult.handled;
    }
    if (_nodes.isEmpty ||
        focus?.context == null ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        focus!.context!.findAncestorStateOfType<EditableTextState>() != null ||
        _isInConflict(focus)) {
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
      if (commit.sha == stopSha) {
        // Its conflict is open already, right after the rows for the Tab key.
        if (_stop.isOpen) _rowsFocus.nextFocus();
        return KeyEventResult.handled;
      }
      setState(() => _byKeys = true);
      _toggle(commit.sha, still: false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.contextMenu ||
        key == LogicalKeyboardKey.f10 && keyboard.isShiftPressed) {
      if (commit.sha == stopSha) return KeyEventResult.handled;
      final map = _map.currentState!..show(current, near: true, instant: true);
      final place = map.placeOf(current);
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
    final request = ref.watch(scrollRequestProvider);
    final wanted = request?.repo == repo.id ? request : null;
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

    final firstResult =
        ref.watch(firstResultRequestProvider) == repo.id && !async.isLoading;
    if (firstResult) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeResults());
    }

    ref
      ..listen(commitGraphDataProvider(repo), (_, next) {
        _tellHeadLine(next.value);
      })
      ..listen<OpenPreview?>(openPreviewProvider(repo.id), _onPreview)
      ..listen<String?>(openStackProvider(repo.id), (_, now) {
        if (now == null && _rowsFocus.context != null) {
          _rowsFocus.requestFocus();
        }
      });
    final drawn = ref.watch(drawnPreviewProvider(repo));

    final search = ref.watch(commitSearchProvider(repo.id));
    final searchActive = !search.isEmpty;

    final graph = async.isLoading && !async.hasValue && _last.data != null
        ? AsyncData(_last.data!)
        : async;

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
                ref.read(scrollRequestProvider.notifier).show(repo.id, sha);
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
          StackPushBand(repo: repo),
          if (searchActive && search.invalidDate == null &&
              graph.asData?.value.search == search)
            _SearchCount(repo: repo, data: graph.requireValue),
          Expanded(
            child: _withPreview(
              SkeletonHandoff(
                skeleton: const GraphSkeleton(),
                child: graph.when(
                  skipLoadingOnReload: true,
                  data: (now) {
                    _followSearch(now);
                    if (searchActive) _stop.clear();
                    final data =
                        (searchActive
                            ? null
                            : _followStop(now, loading: async.isLoading)) ??
                        _follow(now, searchActive ? null : drawn);
                    final future = _future;
                    if (data.nodes.isEmpty) {
                      if (search.invalidDate case final field?) {
                        return AppEmptyState(
                          icon: Icons.search,
                          title: '$field: needs a date',
                          message: 'Try $field:2026-12-26 or $field:7d.',
                        );
                      }
                      if (search.unknownFilter case final name?) {
                        return AppEmptyState(
                          icon: Icons.search,
                          title: '$name: is not a filter',
                          message: commitFilterHint,
                        );
                      }
                      return searchActive
                          ? const AppEmptyState(
                              icon: Icons.account_tree_outlined,
                              title: 'No commits match the search',
                            )
                          : _NoCommits(repo: repo);
                    }
                    if (!identical(data.nodes, _nodes)) {
                      _nodes = data.nodes;
                      _found.clear();
                    }
                    final refsBySha = _withStacks(data.refsBySha);
                    final subjectWidth = searchActive
                        ? _measureResults(refsBySha)
                        : CommitRow.maxSubjectWidth;
                    // Paint the destination now. Consuming the request and
                    // handing over focus must wait until after layout.
                    final target = firstResult && searchActive
                        ? _nodes.first.commit.sha
                        : wanted?.sha;
                    final requested = future == null && !async.isLoading
                        ? _rowOf(target)
                        : -1;
                    final selection = ref.watch(selectedCommitShaProvider);
                    final selected = requested >= 0 && target != stopSha
                        ? target
                        : selection;
                    final previous = ref.watch(openedCommitProvider(repo.id));
                    final opened =
                        previous != null && requested >= 0 && target != stopSha
                        ? target
                        : previous;
                    final openRow = future == null ? _rowOf(opened) : -1;
                    if (future == null &&
                        opened != null &&
                        openRow < 0 &&
                        !async.isLoading) {
                      _closeLost(opened);
                    }
                    final height = opened == null ? 0.0 : _openHeight(opened);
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
                            returns: _returns,
                            revealOpen: _revealOpen,
                            nodes: data.nodes,
                            openIndex: openRow < 0 ? null : openRow,
                            openHeight: height,
                            openBuilder: (context) =>
                                _opened(data.nodes[openRow].commit),
                            conflict: _stop.isOpen ? _conflictOf(repo) : null,
                            onGhostsGone: () {
                              if (mounted) setState(_stop.clear);
                            },
                            ghosts: _ghosts(data),
                            origins: _origins,
                            keepRowStill: _keepRowStill,
                            restoring: ref
                                .read(busyProvider)
                                .isRunning(
                                  '${repo.id.value}/$restorePointActionKey',
                                ),
                            requestRow: requested < 0 ? null : requested,
                            branch: data.refsBySha[data.headSha?.value]
                                ?.where((r) => r.isCurrent)
                                .firstOrNull
                                ?.name,
                            maxLane: data.maxLane,
                            headSha: data.isDetached
                                ? ref.watch(
                                    repoStatusProvider(
                                      repo,
                                    ).select((s) => s.value?.headSha),
                                  )
                                : (future == null ? data : now).headSha,
                            hasMore: data.hasMore,
                            rowBuilder: (context, i, layout) {
                              final node = data.nodes[i];
                              final sha = node.commit.sha;
                              final here = future == null && i == current;
                              return _row(
                                node,
                                layout,
                                grep: now.search.grep,
                                subjectWidth: subjectWidth,
                                refs: refsBySha[sha.value] ?? const [],
                                bisect: bisectAsync.value,
                                isPreview:
                                    sha == stopSha ||
                                    (future?.ghosts.commits.contains(sha) ??
                                        false),
                                // The new tip stays marked while the rest of
                                // the window follows.
                                isSelected: future != null
                                    ? data.headSha == sha
                                    : sha == stopSha
                                    ? here && selected == null
                                    : selected == sha,
                                focused: _focused && here,
                                isOpen: sha == stopSha
                                    ? _stop.isOpen
                                    : future == null && opened == sha,
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                  loading: () => null,
                  // The conflict can be solved without the graph.
                  error: (e, _) => widget.inConflict
                      ? ConflictResolutionPanel(repo: repo)
                      : AppErrorState(
                          message: 'Failed to load graph',
                          detail: '$e',
                          onRetry: () =>
                              ref.invalidate(commitGraphDataProvider(repo)),
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The card over the graph, and the signs that open it.
  Widget _withPreview(Widget graph) {
    final repo = widget.repo;
    return LayoutBuilder(
      builder: (context, space) => Stack(
        children: [
          Positioned.fill(
            child: SignDragLayer(
              key: _drag,
              controller: _controller,
              enabled: () =>
                  ref.read(openPreviewProvider(repo.id)) == null &&
                  ref.read(openStackProvider(repo.id)) == null,
              onDrop: _dropped,
              onMenu: (place, at) => unawaited(
                _showCommitContextMenu(
                  context,
                  ref,
                  _nodes.firstWhere((n) => n.commit.sha == place.sha).commit,
                  at,
                  sign: place,
                ),
              ),
              child: graph,
            ),
          ),
          Positioned(
            right: _cardRight,
            top: _cardTop,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.max(0, space.maxWidth - 2 * _cardRight),
                maxHeight: math.max(0, space.maxHeight - _cardTop - 16),
              ),
              child: Consumer(
                builder: (context, ref, _) {
                  if (ref.watch(openStackProvider(repo.id)) case final stack?) {
                    return PreviewCardPlace(
                      onTapElsewhere: _closeStack,
                      card: StackCard(
                        key: ValueKey(stack),
                        branch: stack,
                        preview: ref.watch(stackPreviewProvider((repo, stack))),
                        onConfirm: (plan) => unawaited(_updateStack(plan)),
                        onClose: _closeStack,
                      ),
                    );
                  }
                  final open = ref.watch(openPreviewProvider(repo.id));
                  return PreviewCardPlace(
                    onTapElsewhere: _closePreview,
                    card: open == null || open.applying != null
                        ? null
                        : PreviewCard(
                            repo: repo,
                            open: open,
                            preview: ref.watch(
                              branchPreviewProvider((repo, open.request)),
                            ),
                            onConfirm: (shown) =>
                                unawaited(_confirm(open, shown)),
                            onClose: _closePreview,
                          ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The signs, with the place of each branch in its stack.
  Map<String, List<RefDecoration>> _withStacks(
    Map<String, List<RefDecoration>> refs,
  ) {
    final marks = ref.watch(stackMarksProvider(widget.repo));
    if (_marked case (
      final from,
      final by,
      final marked,
    ) when identical(from, refs) && identical(by, marks)) {
      return marked;
    }
    // A row is built again when its list is another one.
    final marked = marks.isEmpty
        ? refs
        : {
            for (final MapEntry(key: sha, value: signs) in refs.entries)
              sha: signs.any((r) => r.isBranchHere && marks.containsKey(r.name))
                  ? [
                      for (final r in signs)
                        r.isBranchHere ? r.on(marks[r.name]) : r,
                    ]
                  : signs,
          };
    _marked = (refs, marks, marked);
    return marked;
  }

  static const double _cardRight = 24;
  static const double _cardTop = 64;

  /// Lets the stop of a commit be dragged onto the sign of the current branch.
  Widget _withStop(Widget row, CommitNode node, GraphLayout layout) {
    final hidden = layout.hiddenFromLane;
    if (hidden != null && node.lane >= hidden) return row;
    final palette = AppPalette.of(context);
    final metrics = AppSpacing.of(context).graph;
    final color = palette.lanePalette[node.color % palette.lanePalette.length];
    const reach = 11.0;
    return Stack(
      children: [
        row,
        Positioned(
          left: metrics.lanePad + node.lane * metrics.laneGap - reach,
          top: metrics.rowHeight / 2 - reach,
          width: 2 * reach,
          height: 2 * reach,
          child: DragHandle(
            place: DragPlace(
              end: PreviewEnd.commit(node.commit.sha),
              sha: node.commit.sha,
            ),
            color: color,
            takes: false,
            picture: _CommitPicture(summary: node.commit.summary, color: color),
            child: const MouseRegion(
              cursor: SystemMouseCursors.grab,
              opaque: false,
              hitTestBehavior: HitTestBehavior.translucent,
            ),
          ),
        ),
      ],
    );
  }

  /// Keep the author column aligned across results, even while scrolling.
  double _measureResults(Map<String, List<RefDecoration>> refs) {
    final scaler = MediaQuery.textScalerOf(context);
    final type = AppTypography.of(context);
    final key = (_nodes, refs, scaler, type);
    if (_searchWidth case (final previous, final width) when previous == key) {
      return width;
    }
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    );
    var width = 0.0;
    for (final node in _nodes) {
      final signs = refs[node.commit.sha.value] ?? const <RefDecoration>[];
      final names = [
        for (final sign in signs) ...[sign.name, ...sign.syncedRemotes],
      ].take(2);
      painter
        ..text = TextSpan(
          children: [
            for (final name in names) TextSpan(text: name, style: type.sign),
            TextSpan(text: node.commit.summary, style: type.message),
          ],
        )
        ..layout();
      // Leave space for the sign ends, tick and gap before the title.
      final row =
          painter.width.ceilToDouble() + names.length * scaler.scale(40);
      width = math.max(width, row);
      if (width >= CommitRow.maxSubjectWidth) {
        width = CommitRow.maxSubjectWidth;
        break;
      }
    }
    painter.dispose();
    _searchWidth = (key, width);
    return width;
  }

  /// A row, the same one as before while nothing in it changes: a preview
  /// moves nearly all of them, and builds only the few it adds.
  Widget _row(
    CommitNode node,
    GraphLayout layout, {
    required String? grep,
    required double subjectWidth,
    required List<RefDecoration> refs,
    required BisectState? bisect,
    required bool isPreview,
    required bool isSelected,
    required bool focused,
    required bool isOpen,
  }) {
    final sha = node.commit.sha;
    final showFocus = sha == _menuSha || focused && _byKeys;
    final look = (
      node.commit,
      node.lane,
      node.color,
      layout,
      grep,
      subjectWidth,
      refs,
      bisect,
      isPreview,
      isSelected,
      focused,
      showFocus,
      isOpen,
      AppPalette.of(context),
      AppSpacing.of(context),
    );
    if (_rows[sha] case (final before, final row) when before == look) {
      return row;
    }
    final row = CommitRow(
      node: node,
      grep: grep,
      subjectWidth: subjectWidth,
      layout: layout,
      now: _now,
      refs: refs,
      bisectMarkers: bisect == null
          ? const []
          : [
              if (bisect.candidate == sha) BisectMarker.candidate,
              if (bisect.good.contains(sha)) BisectMarker.good,
              if (bisect.bad == sha) BisectMarker.bad,
              if (bisect.firstBad == sha) BisectMarker.firstBad,
            ],
      isPreview: isPreview,
      isStop: sha == stopSha,
      isSelected: isSelected,
      focused: focused,
      showFocus: showFocus,
      isOpen: isOpen,
      onTitleFit: !isOpen || sha == stopSha
          ? null
          : (fits) {
              if (!mounted || (_cutTitle == sha) == !fits) return;
              setState(() => _cutTitle = fits ? null : sha);
            },
      // Over a preview, a click only puts it away.
      onTap: () {
        if (_future == null) _click(() => _toggle(sha, still: true));
      },
      onSecondaryTap: (globalPos) {
        if (_future != null || sha == stopSha) return;
        unawaited(
          _showCommitContextMenu(
            context,
            ref,
            node.commit,
            globalPos,
            sign: _drag.currentState?.signAt(globalPos),
          ),
        );
      },
      onRefTap: (r) {
        if (_future == null) _click(() => _select(sha, still: true));
      },
      onRefDoubleTap: (r) {
        if (_future != null) return;
        unawaited(
          checkoutRef(
            context: context,
            ref: ref,
            repo: widget.repo,
            name: r.name,
            isRemote: r.isRemote,
            isTag: r.isTag,
          ),
        );
      },
    );
    if (_rows.length > 400) _rows.clear();
    final whole = isPreview ? row : _withStop(row, node, layout);
    _rows[sha] = (look, whole);
    return whole;
  }

  /// The opened commit is not in the history any more.
  void _closeLost(CommitSha sha) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final opened = openedCommitProvider(widget.repo.id);
        if (ref.read(opened) == sha) ref.read(opened.notifier).state = null;
      });

  double _openHeight(CommitSha sha) {
    final limit = math.max<double>(
      OpenedCommit.minHeight,
      _draggedHeight ??
          ref.watch(
            appSettingsProvider.select<double>((s) => s.openedCommitHeight),
          ),
    );
    // Until this one is read, the height of the last: the rows move less.
    if (_fitted case (final measured, final height)) {
      return math.min(
        limit,
        measured == sha ? height : math.max(OpenedCommit.minHeight, height),
      );
    }
    return limit;
  }

  Widget _opened(CommitInfo commit) => OpenedCommit(
    key: ValueKey(commit.sha),
    repo: widget.repo,
    commit: commit,
    passingBy: _skimming,
    titleCut: _cutTitle == commit.sha,
    onFit: (height) {
      final fit = (commit.sha, height.roundToDouble());
      if (mounted && _fitted != fit) setState(() => _fitted = fit);
    },
    onResize: (height, {required done}) {
      final wanted = math.max(OpenedCommit.minHeight, height);
      setState(() => _draggedHeight = done ? null : wanted);
      if (!done) return;
      unawaited(
        ref.read(appSettingsProvider.notifier).setOpenedCommitHeight(wanted),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final row = _rowOf(commit.sha);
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
    Offset globalPos, {
    DragPlace? sign,
  }) async {
    // A second click, before the menu is drawn.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final repo = widget.repo;
    final sha = commit.sha;
    final reads = ref.read(gitReadOperationsProvider);
    final isTip =
        commit.parentShas.isNotEmpty &&
        ref.read(commitGraphDataProvider(repo)).value?.headSha == sha;
    final parents =
        ref.read(branchParentsProvider(repo)).value ??
        const BranchParents.none();
    // What git has not said yet, or cannot say, leaves its entries off.
    HistoryState? history;
    var canReplay = false;
    var canUndoLastCommit = false;
    var knowsAddition = false;
    String? whyNoAddition;
    var bisectRunning = true;
    List<AppContextMenuEntry<String>> entries() => [
      if (sign != null) ...[
        AppMenuItem(
          value: 'join',
          label: 'Merge or move ${sign.end.name}…',
          icon: Icons.merge_type,
        ),
        if (sign.end.isLocal && !sign.isTag)
          ...stackMenu(parents, sign.end.name),
        const AppMenuDivider(),
      ],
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
      // The first commit has nothing under it to put the others on.
      if (commit.parentShas.isNotEmpty)
        const AppMenuItem(
          value: 'interactive_rebase',
          label: 'Interactive rebase from here…',
          icon: Icons.format_list_numbered,
        ),
      AppMenuItem(
        value: 'reword',
        label: 'Reword message…',
        icon: Icons.edit_note,
        enabled: canReplay,
      ),
      AppMenuItem(
        value: 'edit_commit',
        label: 'Edit (amend) here',
        icon: Icons.build_outlined,
        enabled: canReplay,
      ),
      additionItem(
        'add_taken',
        whyNot: whyNoAddition,
        known: knowsAddition,
      ),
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
      AppMenuItem(
        value: 'compare_now',
        label: 'Compare with now…',
        icon: Icons.compare,
        enabled: history != null && history!.head != sha,
      ),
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
      if (isTip) ...[
        AppMenuItem(
          value: 'undo_last_commit',
          label: 'Undo last commit (soft reset)',
          icon: Icons.undo_outlined,
          enabled: canUndoLastCommit,
        ),
        const AppMenuDivider(),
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
    ];
    final preferred = [
      if (sign != null) 'join',
      if (isTip) ...[
        'reword',
        'add_taken',
        'branch_here',
      ] else ...[
        'merge',
        'compare_now',
        'cherry_pick',
      ],
      'copy_sha',
    ];
    final shown = ValueNotifier(prioritizeMenu(entries(), preferred));
    Future<void> learn(Future<void> Function() read) async {
      try {
        await read();
        shown.value = prioritizeMenu(entries(), preferred);
      } on Object {
        // What it was about stays off, or the panel is gone.
      }
    }

    unawaited(
      learn(() async => history = await reads.getHistory(repo)).then((_) {
        final read = history;
        if (read == null) return;
        unawaited(
          learn(() async => canReplay = await reads.canReplay(repo, sha, read)),
        );
        if (!isTip || read.head != sha) return;
        unawaited(
          learn(
            () async => canUndoLastCommit = await _canUndoLastCommit(
              ref,
              repo,
              commit,
            ),
          ),
        );
      }),
    );
    unawaited(
      learn(() async {
        whyNoAddition = await whyNotAdd(ref, repo, sha);
        knowsAddition = true;
      }),
    );
    unawaited(
      learn(
        () async => bisectRunning =
            await ref.read(repoStateProvider(repo).future) ==
            InProgressOp.bisect,
      ),
    );
    setState(() => _menuSha = sha);
    final selected = await AppContextMenu.showChanging<String>(
      context,
      globalPosition: globalPos,
      entries: shown,
    );
    if (mounted) setState(() => _menuSha = null);

    if (selected == null || !context.mounted) return;
    // Opening another repository unmounts this panel under an open dialog;
    // the actions that rewrite history still have to say they did not run.
    final actions = ref.read(gitActionsControllerProvider);

    if (selected.startsWith('stack_')) {
      return runStackMenu(context, ref, repo, sign!.end.name, selected);
    }
    switch (selected) {
      case 'bisect_start':
        await _startBisect(context, sha);

      case 'join':
        await openBranchPreview(ref, repo, source: sign!.end);

      case 'merge':
        await openBranchPreview(
          ref,
          repo,
          source: sign?.end ?? PreviewEnd.commit(sha),
          action: PreviewAction.merge,
        );

      case 'rebase':
        await openBranchPreview(
          ref,
          repo,
          target: sign?.end ?? PreviewEnd.commit(sha),
          action: PreviewAction.rebase,
        );

      case 'add_taken':
        showView(ref, MainView.changes);
        await askToAdd(ref, repo, commit);

      case 'compare_now':
        await CompareRefsDialog.showWithNow(
          context,
          repo: repo,
          commit: commit,
          head: history!,
        );

      case 'interactive_rebase':
        final bool isHere;
        try {
          final head = history ?? await reads.getHistory(repo);
          isHere =
              (await reads.countDivergence(repo, sha, head.head)).left == 0;
        } on GitReadException catch (error) {
          if (context.mounted) {
            ref.read(actionFeedbackProvider).showActionFailure(error.message);
          }
          return;
        }
        if (!context.mounted) return;
        final plan = await InteractiveRebaseDialog.show(
          context,
          repo: repo,
          // A commit of another branch is what the current one can go on.
          onto: isHere ? commit.parentShas.first : sha,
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
          note: Consumer(
            builder: (_, ref, _) => PublishedWarning(
              ref.watch(publishedOnProvider((repo, sha))),
              inset: 0,
            ),
          ),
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
        await BranchCreateDialog.show(
          context,
          repo,
          at: sha,
          on: sign != null && sign.end.isLocal && !sign.isTag
              ? sign.end.name
              : null,
        );

      case 'tag_here':
        if (!context.mounted) return;
        await TagCreateDialog.show(context, repo, at: sha);

      case 'copy_sha':
        await Clipboard.setData(ClipboardData(text: sha.value));

      case 'copy_short_sha':
        await Clipboard.setData(ClipboardData(text: sha.short()));

      case 'undo_last_commit':
        await _undoLastCommit(context, actions, commit, history!);

      case 'reset_soft':
        await _doReset(context, actions, commit, ResetMode.soft, history!);

      case 'reset_mixed':
        await _doReset(context, actions, commit, ResetMode.mixed, history!);

      case 'reset_hard':
        await _doReset(context, actions, commit, ResetMode.hard, history!);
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
    final repo = widget.repo;
    await appPromptText(
      context,
      'Start bisect at ${bad.short()}',
      subtitle: 'This commit is bad. Enter a known good commit or tag.',
      label: 'Known good commit or tag',
      confirmLabel: 'Start',
      submit: (good) async {
        if (good.isEmpty) return 'Enter a known good ref.';
        if (!mounted || widget.repo != repo) return 'The repository changed.';
        final run = await _refreshBisect(
          'start',
          () => ref.read(gitActionsServiceProvider).bisectStart(
            repo,
            bad.value,
            good,
          ),
        );
        return run.value?.outcome == ActionOutcome.success
            ? null
            : run.value?.message ?? 'Could not start bisect.';
      },
    );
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
          '“${nameOfCommit(commit)}” goes away. Its changes stay in the files, '
          'ready to commit again.',
      confirmLabel: 'Undo commit',
    );
    if (!confirmed) return;
    await actions.reset(repo, parent, ResetMode.soft, history);
  }

  Future<void> _doReset(
    BuildContext context,
    GitActionsController actions,
    CommitInfo commit,
    ResetMode mode,
    HistoryState history,
  ) async {
    final repo = widget.repo;
    if (mode == ResetMode.hard) {
      if (!context.mounted) return;
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Go back to “${nameOfCommit(commit)}”?',
        body: [
          if (history.head != commit.sha)
            'The branch leaves the commits after this one.',
          'Every change that is not in a commit goes away.',
          restorePointNote,
        ].join(' '),
        confirmLabel: 'Reset',
        hold: true,
      );
      if (!confirmed) return;
    }
    await actions.reset(repo, commit.sha, mode, history);
  }

  /// Single-field multiline prompt — used for commit messages.
  Future<String?> _promptMultiline(
    BuildContext context,
    String title, {
    required String label,
    String? initial,
    Widget? note,
  }) async {
    var text = initial ?? '';
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final palette = AppPalette.of(ctx);
        return AppDialog(
          title: title,
          width: 520,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                initialValue: text,
                onChanged: (value) => text = value,
                autofocus: true,
                minLines: 4,
                maxLines: 10,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: palette.fg0),
                decoration: appInputDecoration(ctx, label: label),
              ),
              ?note,
            ],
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

class _SearchCount extends ConsumerWidget {
  const _SearchCount({required this.repo, required this.data});
  final RepoLocation repo;
  final GraphData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final total = ref.watch(commitCountProvider(repo)).asData?.value;
    final counted = data.hasMore && data.query != null
        ? ref.watch(searchCountProvider((repo, data.query!)))
        : null;
    final hits = counted == null ? data.nodes.length : counted.asData?.value;
    final least = counted != null && counted.hasValue
        ? graphPageSize + searchCountLimit
        : data.nodes.length;
    final count = hits == null ? 'At least $least' : '$hits';
    return Padding(
      padding: AppSpacing.of(context).panel,
      child: Text(
        total == null || total < (hits ?? data.nodes.length)
            ? '$count matching ${hits == 1 ? 'commit' : 'commits'}'
            : '$count of $total ${total == 1 ? 'commit' : 'commits'}',
        style: AppTypography.of(context).body.copyWith(
          color: AppPalette.of(context).fg2,
        ),
      ),
    );
  }
}

/// The history before the first commit: it leads to the files waiting for it.
class _NoCommits extends ConsumerWidget {
  const _NoCommits({required this.repo});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visibility = hiddenRefsProvider(repo.id);
    if (ref.watch(visibility).isNotEmpty) {
      return AppEmptyState(
        icon: Icons.visibility_off_outlined,
        title: 'All branches are hidden',
        actionLabel: 'Show all branches',
        actionIcon: Icons.visibility_outlined,
        onAction: ref.read(visibility.notifier).showAll,
      );
    }
    final entries = ref.watch(repoStatusProvider(repo)).value?.entries;
    const title = 'No commits in this repository';
    const icon = Icons.account_tree_outlined;
    if (entries == null) return const AppEmptyState(icon: icon, title: title);
    if (entries.isEmpty) {
      return const AppEmptyState(
        icon: icon,
        title: title,
        message:
            'Put files in its folder: they show up in Changes, where you save '
            'them in the first commit.',
      );
    }
    return AppEmptyState(
      icon: icon,
      title: title,
      actionIcon: Icons.arrow_forward,
      // Git tells a new folder, not how many files are in it.
      actionLabel: entries.any((entry) => entry.path.endsWith('/'))
          ? 'See the files here'
          : entries.length == 1
          ? 'See the file here'
          : 'See the ${entries.length} files here',
      onAction: () => showView(ref, MainView.changes),
    );
  }
}

/// A commit under the pointer.
class _CommitPicture extends StatelessWidget {
  const _CommitPicture({required this.summary, required this.color});

  final String summary;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: EdgeInsets.symmetric(
        horizontal: spacing.sm,
        vertical: spacing.xs,
      ),
      decoration: BoxDecoration(
        color: palette.bg1,
        borderRadius: AppRadii.of(context).signRadius,
        border: Border.all(color: color, width: 1.5),
      ),
      child: Text(
        summary,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.of(context).body.copyWith(color: palette.fg0),
      ),
    );
  }
}
