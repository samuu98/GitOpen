import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/action_band.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/github/comment_body.dart';
import 'package:gitopen/ui/github/comment_composer.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_mutation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/github_state.dart';
import 'package:gitopen/ui/github/pull_request_files_view.dart';
import 'package:gitopen/ui/github/pull_request_forms.dart';
import 'package:gitopen/ui/github/pull_request_review_drawer.dart';
import 'package:gitopen/ui/github/review_drafts.dart';
import 'package:gitopen/ui/github/stacked_pull_requests.dart';
import 'package:gitopen/ui/github/workflow_run_detail_view.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

class PullRequestDetailView extends ConsumerStatefulWidget {
  const PullRequestDetailView({
    required this.repo,
    required this.slug,
    required this.token,
    required this.number,
    super.key,
    this.onBack,
  });

  final RepoLocation repo;
  final RepoSlug slug;
  final String token;
  final int number;

  /// Goes back to the list, when this took its place.
  final VoidCallback? onBack;

  @override
  ConsumerState<PullRequestDetailView> createState() =>
      _PullRequestDetailViewState();
}

class _PullRequestDetailViewState extends ConsumerState<PullRequestDetailView> {
  static const double _drawerWidth = 280;

  /// Under the files, where there is no room beside them.
  static const double _drawerHeight = 180;

  /// Null until asked: then it is open where there is room for it.
  bool? _isReviewOpen;
  bool _expanded = false;

  /// Before each new read while GitHub checks if it can be merged. After the
  /// last one it is up to the person.
  static const _pauses = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 16),
    Duration(seconds: 30),
  ];
  Timer? _nextRead;
  int _reads = 0;

  GitHubPrKey get _key =>
      (slug: widget.slug, token: widget.token, number: widget.number);

  StateProvider<String?> get _error => pullRequestErrorProvider((
    pull: (slug: widget.slug, number: widget.number),
    part: PullRequestPart.change,
  ));

  @override
  void dispose() {
    _nextRead?.cancel();
    super.dispose();
  }

  /// Reads the pull request again after a while, for as long as it [isChecking]
  /// and there are pauses left.
  void _followCheck({required bool isChecking}) {
    if (!isChecking) {
      _nextRead?.cancel();
      _nextRead = null;
      _reads = 0;
    } else if (_nextRead == null && _reads < _pauses.length) {
      _nextRead = Timer(_pauses[_reads++], _readAgain);
    }
  }

  /// Not through the provider: a read nobody asked for must not put its error
  /// in place of the pull request.
  Future<void> _readAgain() async {
    MergeBlock? block;
    try {
      final now = await ref
          .read(gitHubApiProvider)
          .getPullRequest(widget.slug, widget.number, token: widget.token);
      block = now.mergeBlock;
    } on Object {
      block = null;
    }
    // Another read by hand may have taken its place.
    if (!mounted || _nextRead == null || _nextRead!.isActive) return;
    _nextRead = null;
    if (block == null || block == MergeBlock.checking) {
      _followCheck(isChecking: true);
    } else {
      ref.invalidate(githubPullRequestDetailProvider(_key));
    }
  }

  @override
  Widget build(BuildContext context) {
    final key = _key;
    // The files follow the head by themselves.
    ref.listen(githubPullRequestDetailProvider(key), (previous, next) {
      final before = previous?.value?.headSha;
      final after = next.value?.headSha;
      if (before != null && after != null && before != after) {
        ref.invalidate(githubReviewThreadsProvider(key));
      }
    });
    final pending = githubMutationPending(
      ref,
      widget.repo,
      'pr/${widget.number}',
    );
    final error = ref.watch(_error);
    final verdict = ref.watch(
      reviewDraftsProvider((
        slug: widget.slug,
        number: widget.number,
      )).select((s) => s.verdicts[widget.token]),
    );
    final detailAsync = ref.watch(githubPullRequestDetailProvider(key));
    final warnings = mergeWarnings(ref, key, detailAsync.value?.headSha ?? '');
    final sha = detailAsync.isLoading ? null : detailAsync.value?.headSha;
    final checks = sha == null || sha.isEmpty
        ? null
        : ref.watch(
            githubChecksProvider((
              slug: widget.slug,
              token: widget.token,
              sha: sha,
            )),
          );
    _followCheck(
      isChecking: detailAsync.value?.mergeBlock == MergeBlock.checking,
    );
    return SkeletonHandoff(
      skeleton: const _DetailSkeleton(),
      child: detailAsync.when(
        skipLoadingOnReload: true,
        loading: () => null,
        error: (e, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.onBack case final onBack?) _BackButton(onBack),
            Expanded(
              child: Center(
                child: GitHubApiErrorView(
                  repo: widget.repo,
                  error: e,
                  onRetry: () =>
                      ref.invalidate(githubPullRequestDetailProvider(key)),
                ),
              ),
            ),
          ],
        ),
        data: (detail) => LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isReviewOpen = _isReviewOpen ?? width >= 1200;
            final folded = isReviewOpen && !_expanded;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PullRequestHeader(
                  detail: detail,
                  checks: checks,
                  width: width,
                  onChecks: () => _showChecks(detail, checks!.requireValue),
                  folded: folded,
                  onFold: () => setState(() => _expanded = !_expanded),
                  hasWarnings: warnings.isNotEmpty,
                  isApproved: verdict?.commitSha == detail.headSha
                      ? verdict?.approved
                      : null,
                  error: error,
                  pending: pending,
                  onBack: widget.onBack,
                  onReload: _reload,
                  isReviewOpen: isReviewOpen,
                  onReview: () => setState(() {
                    _isReviewOpen = !isReviewOpen;
                    _expanded = false;
                  }),
                  onEdit: () => _edit(detail),
                  onClose: _close,
                  onReopen: () => _update(
                    const UpdatePullRequestRequest(state: 'open'),
                    successMessage: 'Reopened #${widget.number}',
                  ),
                  onReady: detail.isDraft ? () => _ready(detail) : null,
                  onMerge: () => _merge(detail),
                ),
                if (!folded && detail.isOpen)
                  ?_retarget(detail, pending: pending),
                Expanded(
                  child: _body(
                    context,
                    detail,
                    width,
                    isReviewOpen: isReviewOpen,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Offers to follow the branch this one goes into, once that is merged.
  Widget? _retarget(PullRequestDetail detail, {required bool pending}) {
    final merged = ref
        .watch(
          mergedParentProvider((
            repo: widget.repo,
            slug: widget.slug,
            token: widget.token,
            head: detail.headRef,
            base: detail.baseRef,
          )),
        )
        .value;
    if (merged == null) return null;
    final (:number, :base) = merged;
    return ActionBand(
      text:
          '#$number merged ${detail.baseRef} into $base, and this pull request '
          'still goes into ${detail.baseRef}.',
      actions: [
        AppButton.secondary(
          compact: true,
          label: 'Change base to $base',
          onPressed: pending
              ? null
              : () => _update(
                  UpdatePullRequestRequest(base: base),
                  successMessage: '#${detail.number} now goes into $base.',
                ),
        ),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    PullRequestDetail detail,
    double width, {
    required bool isReviewOpen,
  }) {
    final files = PullRequestFilesView(
      reviewing: isReviewOpen,
      repo: widget.repo,
      slug: widget.slug,
      token: widget.token,
      number: widget.number,
    );
    final drawer = PullRequestReviewDrawer(
      repo: widget.repo,
      slug: widget.slug,
      token: widget.token,
      number: widget.number,
      headSha: detail.headSha,
    );
    final line = ColoredBox(
      color: AppPalette.of(context).border,
      child: const SizedBox(width: 1, height: 1),
    );
    final below = width < 620;
    // The files keep their place in the tree, and with it what is on screen,
    // with the drawer and without.
    return Flex(
      direction: below ? Axis.vertical : Axis.horizontal,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: files),
        if (isReviewOpen) ...[
          line,
          SizedBox(
            width: below ? null : _drawerWidth,
            height: below ? _drawerHeight : null,
            child: drawer,
          ),
        ],
      ],
    );
  }

  void _reload() {
    _followCheck(isChecking: false);
    final sha = ref.read(githubPullRequestDetailProvider(_key)).value?.headSha;
    if (sha != null) {
      ref.invalidate(
        githubChecksProvider((
          slug: widget.slug,
          token: widget.token,
          sha: sha,
        )),
      );
    }
    ref
      ..invalidate(githubPullRequestDetailProvider(_key))
      ..invalidate(githubPullRequestFilesProvider(_key))
      ..invalidate(githubReviewThreadsProvider(_key));
  }

  Future<void> _close() async {
    final confirmed = await ConfirmDialog.show(
      context,
      title: 'Close pull request?',
      body:
          'Pull request #${widget.number} will be closed. It can be reopened.',
      confirmLabel: 'Close',
      dangerous: true,
    );
    if (!confirmed || !mounted) return;
    await _update(
      const UpdatePullRequestRequest(state: 'closed'),
      successMessage: 'Closed #${widget.number}',
    );
  }

  Future<void> _edit(PullRequestDetail detail) async {
    final api = ref.read(gitHubApiProvider);
    final edited = await showEditPullRequestDialog(
      context,
      detail,
      send: (request) => api.updatePullRequest(
        widget.slug,
        widget.number,
        request,
        token: widget.token,
      ),
    );
    if (edited == null || !mounted) return;
    await _runMutation(
      () async {},
      successMessage: 'Updated #${edited.number} ${edited.title}',
    );
  }

  Future<void> _update(
    UpdatePullRequestRequest request, {
    required String successMessage,
  }) async {
    await _runMutation(() async {
      await ref
          .read(gitHubApiProvider)
          .updatePullRequest(
            widget.slug,
            widget.number,
            request,
            token: widget.token,
          );
    }, successMessage: successMessage);
  }

  Future<void> _ready(PullRequestDetail detail) async {
    await _runMutation(() async {
      await ref
          .read(gitHubApiProvider)
          .markPullRequestReadyForReview(
            widget.slug,
            detail.number,
            token: widget.token,
          );
    }, successMessage: 'Marked #${detail.number} ready for review');
  }

  Future<void> _showChecks(PullRequestDetail detail, CheckSummary summary) {
    final key = _key;
    final fallback = Uri.parse('${detail.htmlUrl}/checks');
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return showDialog<void>(
      context: context,
      builder: (context) => AppDialog(
        title: 'Checks for #${detail.number}',
        width: AppDialog.wide,
        contentPadding: EdgeInsets.zero,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final state in [
              CheckState.failure,
              CheckState.pending,
              CheckState.none,
              CheckState.success,
            ])
              for (final check in summary.checks.where((c) => c.state == state))
                HairlineRow(
                  child: AppAnimatedRow(
                    selected: false,
                    padding: spacing.panel,
                    onTap: () {
                      if (check.job case final job?) {
                        unawaited(
                          WorkflowLogDialog.show(
                            context,
                            slug: key.slug,
                            token: key.token,
                            jobId: job.id,
                            jobName: check.name,
                          ),
                        );
                      } else {
                        unawaited(openOnTheWeb(check.url ?? fallback));
                      }
                    },
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                check.name,
                                style: typography.bodyStrong.copyWith(
                                  color: palette.fg0,
                                ),
                              ),
                              if (check.job != null)
                                Text(
                                  'GitHub Actions',
                                  style: typography.meta.copyWith(
                                    color: palette.fg2,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        SizedBox(width: spacing.sm),
                        GitHubStateLabel(switch (state) {
                          CheckState.failure => workflowState(
                            'completed',
                            'failure',
                            palette,
                          ),
                          CheckState.pending => workflowState(
                            'in_progress',
                            null,
                            palette,
                          ),
                          CheckState.success => workflowState(
                            'completed',
                            'success',
                            palette,
                          ),
                          CheckState.none => (
                            icon: Icons.help_outline,
                            words: 'Unknown',
                            color: palette.fg2,
                          ),
                        }),
                        SizedBox(width: spacing.md),
                        if (check.job != null)
                          Text(
                            'View log',
                            style: typography.bodyStrong.copyWith(
                              color: palette.accentCurrent,
                            ),
                          )
                        else
                          Icon(
                            Icons.open_in_new,
                            size: spacing.regularIconSize,
                            color: palette.fg2,
                          ),
                      ],
                    ),
                  ),
                ),
          ],
        ),
        actions: [
          AppButton.secondary(
            onPressed: () => Navigator.pop(context),
            label: 'Close',
          ),
        ],
      ),
    );
  }

  Future<void> _merge(PullRequestDetail detail) async {
    final result = await showMergePullRequestDialog(
      context,
      detail: detail,
      pull: _key,
    );
    if (result == null || !mounted) return;
    await _runMutation(
      () async {
        await ref
            .read(gitHubApiProvider)
            .mergePullRequest(
              widget.slug,
              detail.number,
              result.request,
              token: widget.token,
            );
      },
      successMessage: 'Merged #${detail.number} ${detail.title}',
      merge: true,
    );
  }

  Future<void> _runMutation(
    Future<void> Function() op, {
    required String successMessage,
    bool merge = false,
  }) async {
    // Also when another pull request is on screen by the time GitHub answers.
    final error = ref.read(_error.notifier)..state = null;
    try {
      await runGitHubMutation<void>(
        ref,
        repo: widget.repo,
        key: 'pr/${widget.number}',
        slug: widget.slug,
        token: widget.token,
        pullRequest: widget.number,
        scopes: merge ? {RefreshScope.graph, RefreshScope.sidebar} : const {},
        successMessage: successMessage,
        action: op,
      );
    } on Object catch (e) {
      error.state = errorSentence(e);
      if (!mounted) return;
      if (merge &&
          e is GitHubApiException &&
          e.kind == GitHubApiErrorKind.conflict) {
        ref.invalidate(githubPullRequestDetailProvider(_key));
      }
    }
  }
}

class _PullRequestHeader extends StatelessWidget {
  const _PullRequestHeader({
    required this.detail,
    required this.checks,
    required this.width,
    required this.onChecks,
    required this.folded,
    required this.onFold,
    required this.hasWarnings,
    required this.isApproved,
    required this.error,
    required this.pending,
    required this.onBack,
    required this.onReload,
    required this.isReviewOpen,
    required this.onReview,
    required this.onEdit,
    required this.onClose,
    required this.onReopen,
    required this.onReady,
    required this.onMerge,
  });

  final PullRequestDetail detail;
  final AsyncValue<CheckSummary>? checks;
  final double width;
  final VoidCallback onChecks;
  final bool folded;
  final VoidCallback onFold;
  final bool hasWarnings;

  Widget _checks(BuildContext context) {
    final palette = AppPalette.of(context);
    final loading = checks?.isLoading ?? false;
    final value = loading ? null : checks?.asData?.value;
    final state = value == null ? null : checksState(value, palette);
    final words = [
      state?.words ??
          (loading
              ? 'Checking progress…'
              : value?.total == 0
              ? 'No checks'
              : 'Checks unknown'),
      if (!folded && value != null && value.failed > 0) ...[
        ...value.failedNames,
        if (value.pending > 0) '${value.pending} running',
      ],
    ].join(' · ');
    final available = value != null && value.checks.isNotEmpty;
    final label = Text(
      words,
      maxLines: folded ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.of(context).bodyStrong.copyWith(
        color: state?.color ?? palette.fg2,
      ),
    );
    final size = AppSpacing.of(context).regularIconSize;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: available
              ? AppInteractiveSurface(
                  onTap: onChecks,
                  tooltip: 'View checks',
                  alignment: null,
                  child: (_, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (state != null) ...[
                        Icon(state.icon, color: state.color, size: size),
                        SizedBox(width: AppSpacing.of(context).xxs),
                      ],
                      Flexible(child: label),
                      Icon(Icons.expand_more, color: palette.fg2, size: size),
                    ],
                  ),
                )
              : Tooltip(message: words, child: label),
        ),
        if (!folded)
          AppIconButton(
            icon: Icons.open_in_new,
            tooltip: 'View checks on GitHub',
            onPressed: () => unawaited(
              openOnTheWeb(Uri.parse('${detail.htmlUrl}/checks')),
            ),
          ),
      ],
    );
  }

  /// What the person said of the code that is there now, if anything.
  final bool? isApproved;
  final String? error;
  final bool pending;
  final VoidCallback? onBack;
  final VoidCallback onReload;
  final bool isReviewOpen;
  final VoidCallback onReview;
  final VoidCallback onEdit;
  final VoidCallback onClose;
  final VoidCallback onReopen;
  final VoidCallback? onReady;
  final VoidCallback onMerge;

  String _mergeTooltip(MergeBlock block) => switch (block) {
    MergeBlock.none => 'Merge this pull request',
    MergeBlock.notOpen => 'This pull request is not open',
    MergeBlock.draft => 'Mark the draft as ready before merging',
    MergeBlock.conflicts => 'Resolve the merge conflicts first',
    MergeBlock.blocked =>
      'Blocked by branch protection (required checks or reviews)',
    MergeBlock.behind => 'This branch is out of date with the base branch',
    MergeBlock.checking => 'GitHub is still checking if this can be merged',
  };

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final merge = AppButton(
      // One filled action: a draft is made ready before it is merged.
      kind: onReady == null && !hasWarnings
          ? AppButtonKind.primary
          : AppButtonKind.secondary,
      icon: Icons.merge_type,
      label: 'Merge',
      compact: true,
      tooltip: _mergeTooltip(detail.mergeBlock),
      onPressed: detail.canMerge && !pending ? onMerge : null,
    );
    final review = AppButton.secondary(
      icon: Icons.rate_review_outlined,
      label: 'Review',
      compact: true,
      selected: isReviewOpen,
      onPressed: onReview,
    );
    final verdict = isApproved == null
        ? null
        : GitHubStateLabel(
            isApproved!
                ? (
                    icon: Icons.check,
                    words: 'You approved this',
                    color: palette.onAdded,
                  )
                : (
                    icon: Icons.rate_review_outlined,
                    words: 'You asked for changes',
                    color: palette.accentWarn,
                  ),
          );
    final failed = checks?.value?.state == CheckState.failure;
    final merged = [
      if (detail.mergedBy case final by? when by.isNotEmpty) 'by $by',
      if (detail.mergedAt case final date?)
        DateFormat('d MMMM yyyy, HH:mm').format(date.toLocal()),
    ].join(' · ');
    final title = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '#${detail.number}  ',
            style: TextStyle(color: palette.fg2),
          ),
          TextSpan(text: detail.title),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: typography.title.copyWith(color: palette.fg0),
    );
    return Container(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      padding: EdgeInsets.fromLTRB(
        onBack == null ? spacing.md : spacing.xs,
        spacing.sm,
        spacing.sm,
        spacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (onBack case final onBack?) ...[
                _BackButton(onBack),
                SizedBox(width: spacing.xs),
              ],
              if (folded || failed) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width * .42),
                  child: _checks(context),
                ),
                SizedBox(width: spacing.sm),
              ],
              Expanded(
                child: isReviewOpen
                    ? AppInteractiveSurface(
                        alignment: Alignment.centerLeft,
                        onTap: onFold,
                        tooltip: detail.title,
                        child: (_, _) => title,
                      )
                    : Tooltip(message: detail.title, child: title),
              ),
              SizedBox(width: spacing.sm),
              if (isReviewOpen)
                AppIconButton(
                  icon: folded ? Icons.expand_more : Icons.expand_less,
                  tooltip: folded ? 'Show details' : 'Hide details',
                  onPressed: onFold,
                ),
              if (folded) ...[
                GitHubStateLabel(pullRequestState(detail, palette)),
                if (detail.isMerged && merged.isNotEmpty)
                  Flexible(
                    child: Tooltip(
                      message: merged,
                      child: Text(
                        ' $merged',
                        overflow: TextOverflow.ellipsis,
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                    ),
                  ),
                if (verdict != null) Flexible(child: verdict),
                SizedBox(width: spacing.sm),
                review,
              ],
              AppIconButton(
                icon: Icons.refresh,
                tooltip: 'Read this pull request again',
                onPressed: pending ? null : onReload,
              ),
              if (!folded)
                AppIconButton(
                  icon: Icons.open_in_new,
                  tooltip: 'Open on GitHub',
                  onPressed: () => unawaited(
                    openOnTheWeb(Uri.parse(detail.htmlUrl)),
                  ),
                ),
            ],
          ),
          if (!folded)
            Padding(
              padding: EdgeInsets.only(
                left: onBack == null ? 0 : spacing.xs,
                top: spacing.xxs,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: spacing.md,
                    runSpacing: spacing.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      GitHubStateLabel(pullRequestState(detail, palette)),
                      if (detail.isMerged && merged.isNotEmpty)
                        Text(
                          merged,
                          style: typography.body.copyWith(color: palette.fg0),
                        ),
                      ?verdict,
                      Text(
                        '${detail.headRef} into ${detail.baseRef}',
                        style: typography.body.copyWith(color: palette.fg0),
                      ),
                      Text(
                        '${detail.author}, updated '
                        '${relativeTime(detail.updatedAt, DateTime.now())}',
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                    ],
                  ),
                  if (!failed) _checks(context),
                  SizedBox(height: spacing.xs),
                  Text(
                    detail.body.isEmpty ? 'No description' : detail.body,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: typography.body.copyWith(
                      color: palette.fg2,
                      height: 1.35,
                    ),
                  ),
                  SizedBox(height: spacing.sm),
                  Wrap(
                    spacing: spacing.sm,
                    runSpacing: spacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (onReady != null)
                        AppButton.primary(
                          icon: Icons.publish_outlined,
                          label: pending ? 'Working…' : 'Ready',
                          compact: true,
                          tooltip: 'Ready for review',
                          onPressed: pending ? null : onReady,
                        ),
                      merge,
                      review,
                      AppButton.secondary(
                        icon: Icons.edit_outlined,
                        label: 'Edit',
                        compact: true,
                        onPressed: pending ? null : onEdit,
                      ),
                      if (detail.isOpen)
                        AppButton.secondary(
                          icon: Icons.block,
                          label: 'Close',
                          compact: true,
                          onPressed: pending ? null : onClose,
                        )
                      else if (!detail.isMerged)
                        AppButton.secondary(
                          icon: Icons.refresh,
                          label: 'Reopen',
                          compact: true,
                          onPressed: pending ? null : onReopen,
                        ),
                      if (pending)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const PendingMark(),
                            SizedBox(width: spacing.xs),
                            Text(
                              'Updating…',
                              style: typography.meta.copyWith(
                                color: palette.fg2,
                              ),
                            ),
                          ],
                        )
                      else if (detail.isOpen &&
                          detail.mergeBlock != MergeBlock.none)
                        Text(
                          _mergeTooltip(detail.mergeBlock),
                          style: typography.meta.copyWith(color: palette.fg2),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          if (error case final error?) ...[
            SizedBox(height: spacing.sm),
            ErrorLine(error),
          ],
        ],
      ),
    );
  }
}

class _BackButton extends StatelessWidget {
  const _BackButton(this.onBack);

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => AppIconButton(
    icon: Icons.arrow_back,
    tooltip: 'All pull requests',
    onPressed: onBack,
  );
}

/// The title, what it is about and its actions, before they come.
class _DetailSkeleton extends StatelessWidget {
  const _DetailSkeleton();

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return SkeletonList(
      rows: 4,
      gap: spacing.lg,
      padding: EdgeInsets.fromLTRB(
        spacing.md,
        spacing.lg,
        spacing.xxl,
        spacing.lg,
      ),
    );
  }
}
