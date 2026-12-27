import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/comment_body.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_mutation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/github_state.dart';
import 'package:gitopen/ui/github/pull_request_detail_view.dart';
import 'package:gitopen/ui/github/pull_request_forms.dart';
import 'package:gitopen/ui/github/stacked_pull_requests.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class PullRequestsTab extends ConsumerStatefulWidget {
  const PullRequestsTab({
    required this.repo,
    required this.slug,
    required this.token,
    super.key,
  });

  final RepoLocation repo;
  final RepoSlug slug;
  final String token;

  @override
  ConsumerState<PullRequestsTab> createState() => _PullRequestsTabState();
}

class _PullRequestsTabState extends ConsumerState<PullRequestsTab> {
  static const double _listWidth = 340;

  /// Keeps the open pull request as it is while the window is resized.
  GlobalKey _detail = GlobalKey();
  int? _selectedNumber;
  bool _creating = false;

  @override
  Widget build(BuildContext context) {
    final key = (slug: widget.slug, token: widget.token);
    final async = ref.watch(githubPullRequestsProvider(key));
    void reload() => ref.invalidate(githubPullRequestsProvider(key));
    // Read ahead, for the form of a new one.
    ref.watch(pullRequestProposalProvider(widget.repo));
    return LayoutBuilder(
      builder: (context, constraints) {
        final selected = _selectedNumber;
        final isWide = constraints.maxWidth >= 1240;
        final list = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PullRequestsToolbar(
              count: async.hasError ? null : async.value?.length,
              onCreate: _creating ? null : _createPullRequest,
              onReload: reload,
              pending: _creating,
            ),
            Expanded(
              child: SkeletonHandoff(
                skeleton: const SkeletonList(rowHeight: 14, gap: 44),
                child: async.when(
                  skipLoadingOnReload: true,
                  loading: () => null,
                  error: (e, _) => GitHubApiErrorView(
                    repo: widget.repo,
                    error: e,
                    onRetry: reload,
                  ),
                  data: (prs) => prs.isEmpty
                      ? AppEmptyState(
                          icon: Icons.merge_type_outlined,
                          title: 'No open pull requests',
                          message:
                              'This repository has no open pull requests '
                              'right now.',
                          actionIcon: Icons.refresh,
                          actionLabel: 'Refresh',
                          onAction: reload,
                        )
                      : PageList(
                          child: ListView.builder(
                            itemCount: prs.length,
                            itemBuilder: (_, i) => _PullRequestRow(
                              repo: widget.repo,
                              slug: widget.slug,
                              token: widget.token,
                              pr: prs[i],
                              selected: prs[i].number == selected,
                              besideDetail: selected != null,
                              onSelect: () => setState(
                                () => _select(prs[i].number),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            ),
          ],
        );
        if (selected == null) {
          return Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 800, child: list),
          );
        }
        final detail = PullRequestDetailView(
          key: _detail,
          repo: widget.repo,
          slug: widget.slug,
          token: widget.token,
          number: selected,
          onBack: isWide ? null : () => setState(() => _select(null)),
        );
        if (!isWide) return detail;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: _listWidth, child: list),
            ColoredBox(
              color: AppPalette.of(context).border,
              child: const SizedBox(width: 1),
            ),
            Expanded(child: detail),
          ],
        );
      },
    );
  }

  void _select(int? number) {
    if (number == _selectedNumber) return;
    _selectedNumber = number;
    _detail = GlobalKey();
  }

  Future<void> _createPullRequest() async {
    if (_creating) return;
    setState(() => _creating = true);
    PullRequestProposal? proposal;
    try {
      proposal = await ref.read(
        pullRequestProposalProvider(widget.repo).future,
      );
    } on Object {
      // The form is still usable when the local Git read failed.
    }
    if (!mounted) return;
    setState(() => _creating = false);
    final (heads: stacked, trunks: _, :names) = ref.read(
      serverStacksProvider(widget.repo),
    );
    final current = ref
        .read(repoStatusProvider(widget.repo))
        .value
        ?.currentBranch;
    final api = ref.read(gitHubApiProvider);
    final created = await showCreatePullRequestDialog(
      context,
      stacked: stacked,
      head: proposal == null && current != 'main' ? current : proposal?.head,
      isHeadOnServer:
          proposal == null || current == null || names.containsKey(current),
      base: proposal?.base ?? 'main',
      title: proposal?.title ?? '',
      send: (request) =>
          api.createPullRequest(widget.slug, request, token: widget.token),
    );
    if (created == null || !mounted) return;
    setState(() => _creating = true);
    try {
      final outcome = await runGitHubMutation<PullRequestDetail>(
        ref,
        repo: widget.repo,
        key: 'pr/create',
        slug: widget.slug,
        token: widget.token,
        createdNumber: (created) => created.number,
        successMessage: 'Created #${created.number} ${created.title}',
        action: () async => created,
      );
      if (mounted && outcome.value != null) {
        setState(() => _select(outcome.value!.number));
      }
    } on Object catch (e) {
      ref.read(actionFeedbackProvider).showActionFailure(errorSentence(e));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }
}

class _PullRequestsToolbar extends StatelessWidget {
  const _PullRequestsToolbar({
    required this.count,
    required this.onCreate,
    required this.onReload,
    required this.pending,
  });

  /// Null until the list is read.
  final int? count;
  final VoidCallback? onCreate;
  final VoidCallback onReload;
  final bool pending;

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
              count == null ? 'Open' : '$count open',
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(
                context,
              ).bodyStrong.copyWith(color: palette.fg0),
            ),
          ),
          AppIconButton(
            icon: Icons.refresh,
            tooltip: 'Read the pull requests again',
            onPressed: onReload,
          ),
          SizedBox(width: spacing.xs),
          AppButton.secondary(
            onPressed: onCreate,
            icon: Icons.add,
            label: pending ? 'Creating…' : 'Create PR',
            compact: true,
          ),
        ],
      ),
    );
  }
}

class _PullRequestRow extends ConsumerWidget {
  const _PullRequestRow({
    required this.repo,
    required this.slug,
    required this.token,
    required this.pr,
    required this.selected,
    required this.besideDetail,
    required this.onSelect,
  });

  final RepoLocation repo;
  final RepoSlug slug;
  final String token;
  final PullRequestInfo pr;
  final bool selected;
  final bool besideDetail;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final checks = ref
        .watch(
          githubChecksProvider((slug: slug, token: token, sha: pr.headSha)),
        )
        .value;
    final checked = checks == null ? null : checksState(checks, palette);
    return HairlineRow(
      child: AppAnimatedRow(
        selected: selected,
        onTap: onSelect,
        // The arrows go on from the row that was clicked.
        focusOnTap: true,
        borderRadius: BorderRadius.zero,
        padding: EdgeInsets.fromLTRB(
          spacing.md,
          spacing.sm,
          spacing.sm,
          spacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pr.title,
                    maxLines: besideDetail ? 2 : null,
                    overflow: besideDetail ? TextOverflow.ellipsis : null,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                  SizedBox(height: spacing.xxs),
                  Wrap(
                    spacing: spacing.sm,
                    runSpacing: spacing.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '#${pr.number} ${pr.author}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                      if (!besideDetail && pr.headRef.isNotEmpty)
                        Text(
                          pr.baseRef.isEmpty
                              ? pr.headRef
                              : '${pr.headRef} into ${pr.baseRef}',
                          style: typography.meta.copyWith(color: palette.fg2),
                        ),
                      if (pr.isDraft)
                        GitHubStateLabel(openPullRequestState(palette, true)),
                      if (checked != null) GitHubStateLabel(checked),
                      if (checks?.total == 0)
                        Text(
                          'No checks',
                          style: typography.meta.copyWith(color: palette.fg2),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            SizedBox(width: spacing.xs),
            AppIconButton(
              icon: Icons.call_split,
              tooltip: 'Checkout PR as pr/${pr.number}',
              onPressed: () => checkoutPullRequest(
                context: context,
                ref: ref,
                repo: repo,
                number: pr.number,
              ),
            ),
            AppIconButton(
              icon: Icons.open_in_new,
              tooltip: 'Open on GitHub',
              onPressed: () => unawaited(openOnTheWeb(Uri.parse(pr.htmlUrl))),
            ),
          ],
        ),
      ),
    );
  }
}
