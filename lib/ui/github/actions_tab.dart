import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/github/comment_body.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_mutation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/github_state.dart';
import 'package:gitopen/ui/github/workflow_run_detail_view.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

typedef _RunsKey = ({RepoSlug slug, String token, String? branch});

class GitHubActionsTab extends ConsumerStatefulWidget {
  const GitHubActionsTab({
    required this.repo,
    required this.slug,
    required this.token,
    super.key,
  });

  final RepoLocation repo;
  final RepoSlug slug;
  final String token;

  @override
  ConsumerState<GitHubActionsTab> createState() => _GitHubActionsTabState();
}

class _GitHubActionsTabState extends ConsumerState<GitHubActionsTab> {
  static const _pollInterval = Duration(seconds: 5);
  Timer? _poll;
  int? _selectedRunId;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  // One-shot reschedule while a run is non-terminal; cancelled once everything
  // is done so it never leaves a pending timer for `pumpAndSettle`.
  void _schedulePoll({required bool ongoing, required _RunsKey key}) {
    _poll?.cancel();
    if (!ongoing) return;
    _poll = Timer(_pollInterval, () {
      if (mounted) ref.invalidate(githubWorkflowRunsProvider(key));
    });
  }

  @override
  Widget build(BuildContext context) {
    final branch = ref
        .watch(repoStatusProvider(widget.repo))
        .value
        ?.currentBranch;
    final key = (slug: widget.slug, token: widget.token, branch: branch);
    final async = ref.watch(githubWorkflowRunsProvider(key));
    final child = async.when<Widget?>(
      skipLoadingOnReload: true,
      loading: () => null,
      error: (e, _) => GitHubApiErrorView(
        repo: widget.repo,
        error: e,
        onRetry: () => ref.invalidate(githubWorkflowRunsProvider(key)),
      ),
      data: (runs) {
        _schedulePoll(ongoing: runs.any((r) => !r.isCompleted), key: key);

        WorkflowRunInfo? selected;
        if (_selectedRunId != null) {
          for (final r in runs) {
            if (r.id == _selectedRunId) {
              selected = r;
              break;
            }
          }
        }
        if (selected != null) {
          return Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: WorkflowRunDetailView(
                repo: widget.repo,
                branch: branch,
                slug: widget.slug,
                token: widget.token,
                run: selected,
                onBack: () => setState(() => _selectedRunId = null),
              ),
            ),
          );
        }

        if (runs.isEmpty) {
          return AppEmptyState(
            icon: Icons.play_circle_outline,
            title: branch == null
                ? 'No workflow runs'
                : 'No workflow runs for $branch',
            message: 'Recent GitHub Actions activity will appear here.',
            actionIcon: Icons.refresh,
            actionLabel: 'Refresh',
            onAction: () => ref.invalidate(githubWorkflowRunsProvider(key)),
          );
        }
        final ordered = [...runs]
          ..sort((a, b) {
            final time = a.start.compareTo(b.start);
            return -(time == 0 ? a.id.compareTo(b.id) : time);
          });
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _RunsToolbar(
              count: runs.length,
              branch: branch,
              onReload: () => ref.invalidate(githubWorkflowRunsProvider(key)),
            ),
            Expanded(
              child: PageList(
                child: ListView.builder(
                  itemCount: runs.length,
                  itemBuilder: (_, i) => _RunRow(
                    repo: widget.repo,
                    branch: branch,
                    slug: widget.slug,
                    token: widget.token,
                    run: ordered[i],
                    onOpen: () =>
                        setState(() => _selectedRunId = ordered[i].id),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    return SkeletonHandoff(
      skeleton: const SkeletonList(rowHeight: 14, gap: 44),
      child: child,
    );
  }
}

class _RunsToolbar extends StatelessWidget {
  const _RunsToolbar({
    required this.count,
    required this.branch,
    required this.onReload,
  });

  final int count;
  final String? branch;
  final VoidCallback onReload;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Container(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      padding: EdgeInsets.fromLTRB(
        spacing.md,
        spacing.xs,
        spacing.sm,
        spacing.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              [
                if (count == 1) '1 recent run' else '$count recent runs',
                if (branch case final name? when name.isNotEmpty) 'of $name',
              ].join(' '),
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(
                context,
              ).bodyStrong.copyWith(color: palette.fg0),
            ),
          ),
          AppIconButton(
            icon: Icons.refresh,
            tooltip: 'Read the runs again',
            onPressed: onReload,
          ),
        ],
      ),
    );
  }
}

class _RunRow extends ConsumerWidget {
  const _RunRow({
    required this.repo,
    required this.branch,
    required this.slug,
    required this.token,
    required this.run,
    required this.onOpen,
  });

  final RepoLocation repo;
  final String? branch;
  final RepoSlug slug;
  final String token;
  final WorkflowRunInfo run;
  final VoidCallback onOpen;
  static final _date = DateFormat('EEEE d MMMM yyyy, HH:mm:ss');

  Future<void> _act(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function() op,
    String successMessage, {
    Future<bool> Function()? confirm,
  }) async {
    if (githubMutationPending(ref, repo, 'run/${run.id}')) return;
    if (confirm != null && (!await confirm() || !context.mounted)) return;
    try {
      await runGitHubMutation<void>(
        ref,
        repo: repo,
        key: 'run/${run.id}',
        slug: slug,
        token: token,
        runId: run.id,
        branch: branch,
        successMessage: successMessage,
        action: op,
      );
    } on Object catch (e) {
      ref.read(actionFeedbackProvider).showActionFailure(errorSentence(e));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final meta = typography.meta.copyWith(color: palette.fg2);
    final api = ref.read(gitHubApiProvider);
    final pending = githubMutationPending(ref, repo, 'run/${run.id}');
    return HairlineRow(
      child: AppAnimatedRow(
        selected: false,
        borderRadius: BorderRadius.zero,
        padding: EdgeInsets.fromLTRB(
          spacing.md,
          spacing.sm,
          spacing.sm,
          spacing.sm,
        ),
        onTap: onOpen,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    run.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                  SizedBox(height: spacing.xxs),
                  Wrap(
                    spacing: spacing.sm,
                    runSpacing: spacing.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      GitHubStateLabel(
                        workflowState(run.status, run.conclusion, palette),
                      ),
                      Text(
                        run.headBranch,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                      if (run.start.millisecondsSinceEpoch > 0)
                        Tooltip(
                          message: _date.format(run.start.toLocal()),
                          child: Text(
                            relativeTime(run.start, DateTime.now()),
                            style: meta,
                          ),
                        ),
                      if (run.duration case final duration?)
                        Text(runDuration(duration), style: meta),
                      if (run.headSha.isNotEmpty)
                        Text(
                          run.headSha.length > 7
                              ? run.headSha.substring(0, 7)
                              : run.headSha,
                          style: typography.monoSmall.copyWith(
                            color: palette.fg2,
                          ),
                        ),
                      for (final pr in run.pullRequests)
                        Text('#$pr', style: meta),
                      if (run.event.isNotEmpty)
                        Text(run.event.replaceAll('_', ' '), style: meta),
                    ],
                  ),
                ],
              ),
            ),
            SizedBox(width: spacing.sm),
            if (pending) ...[
              const PendingMark(),
              SizedBox(width: spacing.sm),
            ],
            if (!run.isCompleted)
              AppIconButton(
                icon: Icons.cancel_outlined,
                tooltip: 'Cancel run',
                onPressed: pending
                    ? null
                    : () => _act(
                        context,
                        ref,
                        () => api.cancelWorkflowRun(slug, run.id, token: token),
                        'Workflow run cancelled.',
                        confirm: () => ConfirmDialog.show(
                          context,
                          title: 'Cancel workflow run?',
                          body:
                              'The workflow run "${run.name}" will be '
                              'cancelled.',
                          confirmLabel: 'Cancel run',
                          dangerous: true,
                        ),
                      ),
              ),
            if (run.conclusion == 'failure')
              AppIconButton(
                icon: Icons.play_arrow_outlined,
                tooltip: 'Re-run failed jobs',
                onPressed: pending
                    ? null
                    : () => _act(
                        context,
                        ref,
                        () => api.rerunFailedJobs(slug, run.id, token: token),
                        'Failed jobs started again.',
                      ),
              ),
            AppIconButton(
              icon: Icons.playlist_play,
              tooltip: 'Re-run all jobs',
              onPressed: pending
                  ? null
                  : () => _act(
                      context,
                      ref,
                      () => api.rerunWorkflowRun(slug, run.id, token: token),
                      'Workflow run started again.',
                      confirm: () => confirmRerun(context, run),
                    ),
            ),
            AppIconButton(
              icon: Icons.open_in_new,
              tooltip: 'Open on GitHub',
              onPressed: () => unawaited(openOnTheWeb(Uri.parse(run.htmlUrl))),
            ),
          ],
        ),
      ),
    );
  }
}
