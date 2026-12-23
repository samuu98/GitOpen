import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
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
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/commit_graph/bisect_banner.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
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

  /// Read by the relative times only: a tick redraws them and not the rows.
  final ValueNotifier<DateTime> _now = ValueNotifier(DateTime.now());
  late final Timer _minutes;

  /// The reveal request being looked for in older commits.
  CommitSha? _revealing;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_maybeLoadMore);
    _minutes = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _now.value = DateTime.now(),
    );
  }

  /// Grows the loaded window by a page when the user scrolls near the bottom,
  /// unless a load is already in flight or there is nothing more to fetch.
  void _maybeLoadMore() {
    if (!_controller.hasClients) return;
    final graph = commitGraphDataProvider(widget.repo);
    final async = ref.read(graph);
    final data = async.value;
    if (data == null || async.isLoading) return;
    final pos = _controller.position;
    final rows =
        (pos.pixels + pos.viewportDimension + 800) /
        AppSpacing.of(context).graph.rowHeight;
    final wanted = math.max(1, (rows / graphPageSize).ceil()) * graphPageSize;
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
      if (!_controller.hasClients) return;
      _scrollToRow(index, data);
      ref.read(scrollRequestProvider.notifier).state = null;
      return;
    }
    final feedback = ref.read(actionFeedbackProvider);
    if (!ref.read(commitSearchProvider).isEmpty) {
      ref.read(commitSearchProvider.notifier).state = CommitSearch.none;
      feedback.showActionSuccess('Search cleared to show ${sha.short()}');
      return;
    }
    var failure =
        'No visible branch or tag contains commit ${sha.short()}.';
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

  void _scrollToRow(int index, GraphData data) {
    final spacing = AppSpacing.of(context);
    final rowHeight = spacing.graph.rowHeight;
    final motion = AppMotion.of(context);
    final target = index * rowHeight;
    final position = _controller.position;
    final viewport = position.viewportDimension;
    // A list that has grown out of view measures itself again only when it
    // scrolls, and until then would stop at its old end.
    final rows = data.nodes.length + (data.hasMore ? 1 : 0);
    final maxScroll = math.max<double>(
      0,
      rows * rowHeight + spacing.sm * 2 - viewport,
    );
    position.applyContentDimensions(0, maxScroll);
    // Center the row in the viewport if possible.
    final centered = (target - viewport / 2 + rowHeight / 2).clamp(
      0.0,
      maxScroll,
    );
    if (motion.normal == Duration.zero) {
      _controller.jumpTo(centered);
      return;
    }
    unawaited(
      _controller.animateTo(
        centered,
        duration: motion.normal,
        curve: motion.curve,
      ),
    );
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

    final searchActive = !ref.watch(commitSearchProvider).isEmpty;

    return ColoredBox(
      color: palette.bg1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const CommitGraphSearchField(),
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
                final selected = ref.watch(selectedCommitShaProvider);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: GraphMap(
                        controller: _controller,
                        nodes: data.nodes,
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
                              data.refsBySha[node.commit.sha.value] ?? const [];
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
                            isSelected: selected == node.commit.sha,
                            onTap: () {
                              ref
                                      .read(selectedCommitShaProvider.notifier)
                                      .state =
                                  node.commit.sha;
                            },
                            onSecondaryTap: (globalPos) =>
                                _showCommitContextMenu(
                                  context,
                                  ref,
                                  node.commit,
                                  globalPos,
                                ),
                            onRefTap: (r) {
                              ref
                                      .read(selectedCommitShaProvider.notifier)
                                      .state =
                                  node.commit.sha;
                            },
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
                  ],
                );
              },
              loading: () =>
                  const AppLoadingState.list(rows: 18, rowHeight: 11, gap: 15),
              error: (e, _) => AppErrorState(
                message: 'Failed to load graph',
                detail: '$e',
                onRetry: () => ref.invalidate(commitGraphDataProvider(repo)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCommitContextMenu(
    BuildContext context,
    WidgetRef ref,
    CommitInfo commit,
    Offset globalPos,
  ) async {
    final repo = widget.repo;
    final sha = commit.sha;
    final canUndoLastCommit = await _canUndoLastCommit(ref, repo, commit);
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
        const AppMenuItem(
          value: 'rebase',
          label: 'Rebase current onto this',
          icon: Icons.compare_arrows,
        ),
        const AppMenuItem(
          value: 'interactive_rebase',
          label: 'Interactive rebase from here…',
          icon: Icons.format_list_numbered,
        ),
        const AppMenuItem(
          value: 'reword',
          label: 'Reword message…',
          icon: Icons.edit_note,
        ),
        const AppMenuItem(
          value: 'edit_commit',
          label: 'Edit (amend) here',
          icon: Icons.build_outlined,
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
        const AppMenuItem(
          value: 'reset_soft',
          label: 'Reset (soft)',
          icon: Icons.restore,
        ),
        const AppMenuItem(
          value: 'reset_mixed',
          label: 'Reset (mixed)',
          icon: Icons.restore,
        ),
        const AppMenuItem(
          value: 'reset_hard',
          label: 'Reset (hard)',
          icon: Icons.restore,
          danger: true,
        ),
      ],
    );

    if (selected == null || !context.mounted) return;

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
        if (!confirmed || !context.mounted) return;
        await ref.read(gitActionsControllerProvider).rebase(repo, sha.value);

      case 'interactive_rebase':
        if (!context.mounted) return;
        final plan = await InteractiveRebaseDialog.show(
          context,
          repo: repo,
          onto: sha,
        );
        if (plan == null || !context.mounted) return;
        // On conflict the controller surfaces the snackbar and the
        // ConflictResolutionPanel / repoStateProvider flow takes over.
        await ref
            .read(gitActionsControllerProvider)
            .interactiveRebase(repo, sha, plan);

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
        if (!context.mounted) return;
        await ref
            .read(gitActionsControllerProvider)
            .rewordCommit(repo, sha, message.trim());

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
        if (!confirmed || !context.mounted) return;
        await ref.read(gitActionsControllerProvider).editAtCommit(repo, sha);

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
        await _undoLastCommit(context, ref, commit);

      case 'reset_soft':
        await _doReset(context, ref, sha, ResetMode.soft);

      case 'reset_mixed':
        await _doReset(context, ref, sha, ResetMode.mixed);

      case 'reset_hard':
        await _doReset(context, ref, sha, ResetMode.hard);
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
    WidgetRef ref,
    CommitInfo commit,
  ) async {
    if (commit.parentShas.isEmpty) return;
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
    if (!confirmed || !context.mounted) return;
    await ref
        .read(gitActionsControllerProvider)
        .reset(widget.repo, parent, ResetMode.soft);
  }

  Future<void> _doReset(
    BuildContext context,
    WidgetRef ref,
    CommitSha sha,
    ResetMode mode,
  ) async {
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
    if (!context.mounted) return;
    await ref.read(gitActionsControllerProvider).reset(widget.repo, sha, mode);
  }

  /// Single-field multiline prompt — used for commit messages.
  Future<String?> _promptMultiline(
    BuildContext context,
    String title, {
    required String label,
    String? initial,
  }) async {
    final ctl = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final palette = AppPalette.of(ctx);
        return AppDialog(
          title: title,
          width: 520,
          content: TextField(
            controller: ctl,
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
              onPressed: () => Navigator.pop(ctx, ctl.text),
            ),
          ],
        );
      },
    );
    ctl.dispose();
    return result;
  }
}
