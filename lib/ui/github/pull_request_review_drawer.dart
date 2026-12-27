import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/application/github/review_thread_lines.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/comment_composer.dart';
import 'package:gitopen/ui/github/github_mutation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/review_drafts.dart';
import 'package:gitopen/ui/github/review_thread_view.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The review as a whole, and a comment on the pull request itself.
class PullRequestReviewDrawer extends ConsumerStatefulWidget {
  const PullRequestReviewDrawer({
    required this.repo,
    required this.slug,
    required this.token,
    required this.number,
    required this.headSha,
    super.key,
  });

  final RepoLocation repo;
  final RepoSlug slug;
  final String token;
  final int number;

  /// Of the pull request, for a review sent before its files are there.
  final String headSha;

  @override
  ConsumerState<PullRequestReviewDrawer> createState() =>
      _PullRequestReviewDrawerState();
}

class _PullRequestReviewDrawerState
    extends ConsumerState<PullRequestReviewDrawer> {
  /// Why the review was not sent to GitHub at all.
  String? _refused;

  GitHubPrKey get _key =>
      (slug: widget.slug, token: widget.token, number: widget.number);

  PullRequestId get _pull => (slug: widget.slug, number: widget.number);

  StateProvider<String?> get _commentError =>
      pullRequestErrorProvider((pull: _pull, part: PullRequestPart.comment));

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => _content(context, low: room.maxHeight < 420),
  );

  Widget _content(BuildContext context, {required bool low}) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final fieldGap = low ? spacing.xs : spacing.sm;
    final typography = AppTypography.of(context);
    final drafts = ref.read(reviewDraftsProvider(_pull).notifier);
    final queued = ref.watch(
      reviewDraftsProvider(_pull).select((s) => s.queued.length),
    );
    final isSubmitting = githubMutationPending(
      ref,
      widget.repo,
      'pr/${widget.number}/review',
    );
    final isPending =
        githubMutationPending(
          ref,
          widget.repo,
          'pr/${widget.number}/comment',
        ) ||
        isSubmitting;
    final failed = ref.watch(
      reviewDraftsProvider(_pull).select((s) => s.reviewError),
    );
    final closed = ref.watch(
      githubReviewThreadsProvider(_key).select((t) => t.value?.closed),
    );
    final title = typography.bodyStrong.copyWith(color: palette.fg0);
    final meta = typography.meta.copyWith(color: palette.fg2);
    return ColoredBox(
      color: palette.bg2,
      child: SingleChildScrollView(
        padding: spacing.panel.copyWith(
          top: low ? spacing.sm : spacing.md,
          bottom: spacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (closed != null) ...[
              ReasonLine(commentsClosedReason(closed)),
              SizedBox(height: spacing.md),
            ],
            Text('Review', style: title),
            SizedBox(height: spacing.xxs),
            Text(
              switch (queued) {
                0 => 'Send a summary with your verdict.',
                1 => 'Your verdict includes 1 line comment.',
                _ => 'Your verdict includes $queued line comments.',
              },
              style: meta,
            ),
            SizedBox(height: fieldGap),
            TextField(
              key: const Key('review-summary-body'),
              controller: drafts.summary,
              readOnly: isPending,
              minLines: low ? 1 : 2,
              maxLines: low ? 3 : 6,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(context, label: 'Review summary'),
            ),
            SizedBox(height: fieldGap),
            Wrap(
              spacing: spacing.xs,
              runSpacing: spacing.xs,
              children: [
                for (final (label, event) in const [
                  ('Comment', 'COMMENT'),
                  ('Approve', 'APPROVE'),
                  ('Request changes', 'REQUEST_CHANGES'),
                ])
                  AppButton.secondary(
                    compact: true,
                    onPressed: isPending || closed != null
                        ? null
                        : () => _submitReview(event),
                    label: isSubmitting && event == 'COMMENT'
                        ? 'Submitting…'
                        : label,
                  ),
              ],
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                vertical: low ? spacing.sm : spacing.lg,
              ),
              child: Divider(height: 1, thickness: 1, color: palette.border),
            ),
            Text('Conversation', style: title),
            SizedBox(height: spacing.xxs),
            Text('Post a single comment without a verdict.', style: meta),
            SizedBox(height: fieldGap),
            TextField(
              key: const Key('issue-comment-body'),
              controller: drafts.conversation,
              readOnly: isPending,
              minLines: low ? 1 : 2,
              maxLines: low ? 3 : 6,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'Single comment',
              ),
            ),
            SizedBox(height: fieldGap),
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton.secondary(
                compact: true,
                onPressed: isPending || closed != null
                    ? null
                    : _addIssueComment,
                label: 'Add comment',
              ),
            ),
            for (final error in [
              ?(_refused ?? failed),
              ?ref.watch(_commentError),
            ]) ...[
              SizedBox(height: spacing.sm),
              ErrorLine(error),
            ],
          ],
        ),
      ),
    );
  }

  /// The queued comments where their lines are now, or null when some are gone.
  List<DraftReviewComment>? _comments(
    Iterable<ReviewDraft> queued,
    List<PullRequestFile>? files,
  ) {
    final comments = <DraftReviewComment>[];
    for (final draft in queued) {
      final patch = files
          ?.where((file) => file.filename == draft.path)
          .firstOrNull
          ?.patch;
      final anchor = followAnchor(
        parseGitHubPatch(patch ?? ''),
        draft.anchor!,
        draft.diff,
      );
      if (anchor == null) return null;
      comments.add(
        DraftReviewComment(path: draft.path, body: draft.body, anchor: anchor),
      );
    }
    return comments;
  }

  Future<void> _submitReview(String event) async {
    final drafts = ref.read(reviewDraftsProvider(_pull).notifier);
    final queued = ref.read(reviewDraftsProvider(_pull)).queued.toList();
    final body = drafts.summary.text.trim();
    final changes = ref.read(githubPullRequestFilesProvider(_key)).value;
    final comments = _comments(queued, changes?.files);
    // GitHub refuses it, and says so in worse words.
    final refused = comments == null
        ? 'A comment of the review is on lines that have changed. '
              'Edit or discard it first.'
        : body.isEmpty && event == 'REQUEST_CHANGES' ||
              body.isEmpty && event == 'COMMENT' && comments.isEmpty
        ? 'Write what the review says first.'
        : null;
    if (refused != null) {
      setState(() => _refused = refused);
      return;
    }
    setState(() => _refused = null);
    final request = SubmitReviewRequest(
      event: event,
      body: body,
      comments: comments!,
      // The commit of the lines on screen, also while a newer one loads.
      commitSha: changes?.headSha ?? widget.headSha,
    );
    try {
      await runGitHubMutation<void>(
        ref,
        repo: widget.repo,
        key: 'pr/${widget.number}/review',
        slug: widget.slug,
        token: widget.token,
        pullRequest: widget.number,
        reviewData: true,
        successMessage: 'Reviewed #${widget.number}',
        action: () => drafts.sendReview(request, queued, token: widget.token),
      );
    } on Object {
      // The drafts say it, also when this is closed and opened again.
      return;
    }
  }

  Future<void> _addIssueComment() async {
    final drafts = ref.read(reviewDraftsProvider(_pull).notifier);
    if (drafts.conversation.text.trim().isEmpty) return;
    final error = ref.read(_commentError.notifier)..state = null;
    try {
      await runGitHubMutation<void>(
        ref,
        repo: widget.repo,
        key: 'pr/${widget.number}/comment',
        slug: widget.slug,
        token: widget.token,
        pullRequest: widget.number,
        reviewData: true,
        successMessage: 'Commented on #${widget.number}',
        action: () => drafts.sendComment(token: widget.token),
      );
    } on Object catch (e) {
      error.state = errorSentence(e);
    }
  }
}
