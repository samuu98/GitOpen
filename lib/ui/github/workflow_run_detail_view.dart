import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/github/comment_body.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_mutation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/github_state.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A workflow run's jobs and steps, with rerun / cancel actions and per-job
/// logs. Auto-refreshes while any job is still running.
class WorkflowRunDetailView extends ConsumerStatefulWidget {
  const WorkflowRunDetailView({
    required this.repo,
    required this.branch,
    required this.slug,
    required this.token,
    required this.run,
    required this.onBack,
    super.key,
  });

  final RepoLocation repo;
  final String? branch;
  final RepoSlug slug;
  final String token;
  final WorkflowRunInfo run;
  final VoidCallback onBack;

  @override
  ConsumerState<WorkflowRunDetailView> createState() =>
      _WorkflowRunDetailViewState();
}

class _WorkflowRunDetailViewState extends ConsumerState<WorkflowRunDetailView> {
  static const _pollInterval = Duration(seconds: 5);
  Timer? _poll;

  ({RepoSlug slug, String token, int runId}) get _key =>
      (slug: widget.slug, token: widget.token, runId: widget.run.id);

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Schedule a single refresh while work is ongoing; cancel once terminal.
  /// One-shot (not periodic) so it never blocks `pumpAndSettle` once done.
  void _schedulePoll({required bool ongoing}) {
    _poll?.cancel();
    if (!ongoing) return;
    _poll = Timer(_pollInterval, () {
      if (mounted) ref.invalidate(githubWorkflowJobsProvider(_key));
    });
  }

  Future<void> _act(
    Future<void> Function() op,
    String successMessage, {
    bool cancel = false,
  }) async {
    if (githubMutationPending(ref, widget.repo, 'run/${widget.run.id}')) return;
    if (cancel) {
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Cancel workflow run?',
        body: 'The workflow run "${widget.run.name}" will be cancelled.',
        confirmLabel: 'Cancel run',
        dangerous: true,
      );
      if (!confirmed || !mounted) return;
    }
    try {
      await runGitHubMutation<void>(
        ref,
        repo: widget.repo,
        key: 'run/${widget.run.id}',
        slug: widget.slug,
        token: widget.token,
        runId: widget.run.id,
        branch: widget.branch,
        successMessage: successMessage,
        action: op,
      );
    } on Object catch (e) {
      ref.read(actionFeedbackProvider).showActionFailure(errorSentence(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(githubWorkflowJobsProvider(_key));
    final jobs = async.value;
    final ongoing = jobs == null
        ? !widget.run.isCompleted
        : jobs.any((j) => !j.isCompleted);
    _schedulePoll(ongoing: ongoing);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context),
        Expanded(
          child: SkeletonHandoff(
            skeleton: const SkeletonList(),
            child: async.when(
              skipLoadingOnReload: true,
              loading: () => null,
              error: (e, _) => GitHubApiErrorView(
                repo: widget.repo,
                error: e,
                onRetry: () => ref.invalidate(githubWorkflowJobsProvider(_key)),
              ),
              data: (jobs) => jobs.isEmpty
                  ? const AppEmptyState(
                      icon: Icons.play_circle_outline,
                      title: 'No jobs in this run',
                    )
                  : ListView(
                      children: [
                        for (final job in jobs)
                          _JobSection(
                            slug: widget.slug,
                            token: widget.token,
                            job: job,
                          ),
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context) {
    final palette = AppPalette.of(context);
    final run = widget.run;
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final failed = run.conclusion == 'failure';
    final pending = githubMutationPending(ref, widget.repo, 'run/${run.id}');
    return Container(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: spacing.xs,
        vertical: spacing.sm,
      ),
      child: Row(
        children: [
          AppIconButton(
            icon: Icons.arrow_back,
            tooltip: 'Back to runs',
            onPressed: widget.onBack,
          ),
          SizedBox(width: spacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  run.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: typography.title.copyWith(color: palette.fg0),
                ),
                SizedBox(height: spacing.xxs),
                Wrap(
                  spacing: spacing.md,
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
                      () => ref
                          .read(gitHubApiProvider)
                          .cancelWorkflowRun(
                            widget.slug,
                            run.id,
                            token: widget.token,
                          ),
                      'Workflow run cancelled.',
                      cancel: true,
                    ),
            ),
          if (failed)
            AppIconButton(
              icon: Icons.replay_circle_filled_outlined,
              tooltip: 'Re-run failed jobs',
              onPressed: pending
                  ? null
                  : () => _act(
                      () => ref
                          .read(gitHubApiProvider)
                          .rerunFailedJobs(
                            widget.slug,
                            run.id,
                            token: widget.token,
                          ),
                      'Failed jobs started again.',
                    ),
            ),
          AppIconButton(
            icon: Icons.refresh,
            tooltip: 'Re-run all jobs',
            onPressed: pending
                ? null
                : () => _act(
                    () => ref
                        .read(gitHubApiProvider)
                        .rerunWorkflowRun(
                          widget.slug,
                          run.id,
                          token: widget.token,
                        ),
                    'Workflow run started again.',
                  ),
          ),
          AppIconButton(
            icon: Icons.open_in_new,
            tooltip: 'Open on GitHub',
            onPressed: () => unawaited(openOnTheWeb(Uri.parse(run.htmlUrl))),
          ),
        ],
      ),
    );
  }
}

class _JobSection extends StatelessWidget {
  const _JobSection({
    required this.slug,
    required this.token,
    required this.job,
  });

  final RepoSlug slug;
  final String token;
  final WorkflowJob job;

  static const double _readable = 760;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final duration = job.duration;
    return HairlineRow(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          spacing.md,
          spacing.sm,
          spacing.sm,
          spacing.sm,
        ),
        child: Align(
          alignment: Alignment.topLeft,
          heightFactor: 1,
          child: ConstrainedBox(
            // How a step went stays near its name in a wide window.
            constraints: const BoxConstraints(maxWidth: _readable),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        job.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: typography.bodyStrong.copyWith(
                          color: palette.fg0,
                        ),
                      ),
                    ),
                    SizedBox(width: spacing.sm),
                    GitHubStateLabel(
                      workflowState(job.status, job.conclusion, palette),
                    ),
                    if (duration != null) ...[
                      SizedBox(width: spacing.sm),
                      Text(
                        runDuration(duration),
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                    ],
                    SizedBox(width: spacing.xs),
                    AppIconButton(
                      icon: Icons.article_outlined,
                      tooltip: 'View job log',
                      onPressed: () => WorkflowLogDialog.show(
                        context,
                        slug: slug,
                        token: token,
                        jobId: job.id,
                        jobName: job.name,
                      ),
                    ),
                  ],
                ),
                for (final step in job.steps) _StepRow(step: step),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step});

  final WorkflowStep step;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(top: spacing.xxs, right: spacing.xs),
      child: Row(
        children: [
          Expanded(
            child: Text(
              step.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg2),
            ),
          ),
          SizedBox(width: spacing.sm),
          GitHubStateLabel(
            workflowState(step.status, step.conclusion, palette),
          ),
        ],
      ),
    );
  }
}

/// Modal showing a single job's full log text, fetched on open.
class WorkflowLogDialog extends ConsumerStatefulWidget {
  const WorkflowLogDialog({
    required this.slug,
    required this.token,
    required this.jobId,
    required this.jobName,
    super.key,
  });

  final RepoSlug slug;
  final String token;
  final int jobId;
  final String jobName;

  static Future<void> show(
    BuildContext context, {
    required RepoSlug slug,
    required String token,
    required int jobId,
    required String jobName,
  }) => showDialog<void>(
    context: context,
    builder: (_) => WorkflowLogDialog(
      slug: slug,
      token: token,
      jobId: jobId,
      jobName: jobName,
    ),
  );

  @override
  ConsumerState<WorkflowLogDialog> createState() => _WorkflowLogDialogState();
}

class _WorkflowLogDialogState extends ConsumerState<WorkflowLogDialog> {
  static const double _width = 760;
  static const double _height = 520;

  final _closed = Completer<void>();
  late final Future<String> _log = ref
      .read(gitHubApiProvider)
      .jobLogs(
        widget.slug,
        widget.jobId,
        token: widget.token,
        cancelled: _closed.future,
      );

  @override
  void dispose() {
    _closed.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Dialog(
      child: SizedBox(
        width: _width,
        height: _height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                spacing.md,
                spacing.sm,
                spacing.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Log — ${widget.jobName}',
                      overflow: TextOverflow.ellipsis,
                      style: typography.bodyStrong.copyWith(color: palette.fg0),
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.close,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: FutureBuilder<String>(
                future: _log,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const SkeletonHandoff(
                      skeleton: SkeletonList(),
                      child: null,
                    );
                  }
                  if (snapshot.hasError) {
                    return AppErrorState(
                      message: 'Could not load the log',
                      detail: '${snapshot.error}',
                    );
                  }
                  final text = snapshot.data ?? '';
                  return SingleChildScrollView(
                    padding: EdgeInsets.all(spacing.md),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SelectableText(
                        text.isEmpty ? '(empty log)' : text,
                        style: AppTypography.of(
                          context,
                        ).monoSmall.copyWith(color: palette.fg2),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
