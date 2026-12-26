import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/comment_markdown.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/review_thread_lines.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/comment_body.dart';
import 'package:gitopen/ui/github/comment_composer.dart';
import 'package:gitopen/ui/github/review_drafts.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

/// Why the account may not comment, in words.
String commentsClosedReason(CommentsClosed closed) => switch (closed) {
  CommentsClosed.archived =>
    'This repository is archived: nobody can comment any more.',
  CommentsClosed.locked =>
    'This conversation is locked: only people with write access can comment.',
};

/// The ground of what stands between the lines of a diff.
class ReviewStrip extends StatelessWidget {
  const ReviewStrip({
    required this.child,
    required this.isFocused,
    super.key,
  });

  final Widget child;
  final bool isFocused;

  /// Text is not read across a whole wide window.
  static const double maxWidth = 760;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border.symmetric(
          horizontal: BorderSide(color: palette.border),
        ),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(
            color: isFocused
                ? palette.interactionFocusRing
                : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: spacing.md,
            vertical: spacing.sm,
          ),
          child: Align(
            alignment: Alignment.topLeft,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: maxWidth),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// A conversation, with what the account may do in it.
class ReviewThreadView extends ConsumerStatefulWidget {
  const ReviewThreadView({
    required this.thread,
    required this.pull,
    required this.token,
    required this.commitSha,
    required this.closed,
    required this.focusNode,
    required this.isOffTheDiff,
    super.key,
  });

  final ReviewThread thread;
  final PullRequestId pull;
  final String token;
  final String commitSha;
  final CommentsClosed? closed;
  final FocusNode focusNode;

  /// Its lines are not in the diff: they show with it.
  final bool isOffTheDiff;

  @override
  ConsumerState<ReviewThreadView> createState() => _ReviewThreadViewState();
}

class _ReviewThreadViewState extends ConsumerState<ReviewThreadView> {
  final FocusNode _composer = FocusNode(debugLabel: 'reply');

  /// Resolved threads open on request only.
  bool _isOpened = false;

  ReviewThread get thread => widget.thread;

  @override
  void dispose() {
    _composer.dispose();
    super.dispose();
  }

  ReviewDrafts get _drafts =>
      ref.read(reviewDraftsProvider(widget.pull).notifier);

  void _reply() {
    _drafts.open(ReviewDraft.reply(thread));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composer.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final draft = ref.watch(
      reviewDraftsProvider(
        widget.pull,
      ).select((s) => s.drafts[ReviewDraft.replyId(thread.id)]),
    );
    final isOpened = !thread.isResolved || _isOpened || draft != null;
    final count = thread.comments.length;
    final about = describeAnchor(
      thread.isOnFile ? null : thread.anchor ?? thread.originalAnchor,
    );
    return Focus(
      focusNode: widget.focusNode,
      child: ListenableBuilder(
        listenable: widget.focusNode,
        builder: (context, _) => Semantics(
          container: true,
          explicitChildNodes: true,
          label:
              'Thread by ${thread.comments.first.author} on $about, '
              '${_states(thread).map((s) => s.$2.toLowerCase()).join(', ')}, '
              '${count == 1 ? '1 comment' : '$count comments'}',
          child: ReviewStrip(
            isFocused: widget.focusNode.hasPrimaryFocus,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _heading(context, about, isOpened: isOpened),
                if (isOpened) ...[
                  if (widget.isOffTheDiff && !thread.isOnFile) ...[
                    SizedBox(height: spacing.xs),
                    SuggestedChange(
                      title: 'Written on $about',
                      lines: linesWrittenOn(thread),
                      language: languageForPath(thread.path),
                    ),
                  ],
                  for (final comment in thread.comments) ...[
                    SizedBox(height: spacing.sm),
                    _Comment(comment: comment, thread: thread),
                  ],
                  SizedBox(height: spacing.sm),
                  _foot(context, draft),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static List<(IconData, String)> _states(ReviewThread thread) => [
    if (thread.isResolved)
      (
        Icons.check_circle_outline,
        thread.resolvedBy == null
            ? 'Resolved'
            : 'Resolved by ${thread.resolvedBy}',
      )
    else
      (Icons.chat_bubble_outline, 'Open'),
    if (thread.isOutdated) (Icons.history, 'Outdated'),
  ];

  Widget _heading(
    BuildContext context,
    String about, {
    required bool isOpened,
  }) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final meta = AppTypography.of(context).meta;
    return Row(
      children: [
        Expanded(
          child: ExcludeSemantics(
            child: Wrap(
              spacing: spacing.md,
              children: [
                for (final (icon, words) in _states(thread))
                  _State(
                    icon: icon,
                    words: words,
                    color: thread.isResolved
                        ? palette.onAdded
                        : icon == Icons.history
                        ? palette.accentWarn
                        : palette.fg0,
                  ),
                Text(
                  about[0].toUpperCase() + about.substring(1),
                  style: meta.copyWith(color: palette.fg2),
                ),
                if (!isOpened)
                  Text(
                    '${thread.comments.first.author}: '
                    '${_firstWords(thread.comments.first.body)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: meta.copyWith(color: palette.fg2),
                  ),
              ],
            ),
          ),
        ),
        if (thread.isResolved)
          AppIconButton(
            icon: isOpened ? Icons.expand_less : Icons.expand_more,
            tooltip: isOpened
                ? 'Hide this resolved thread'
                : 'Show this resolved thread',
            onPressed: () => setState(() => _isOpened = !isOpened),
          ),
        if (Uri.tryParse(thread.comments.first.htmlUrl) case final address?
            when address.isScheme('https'))
          AppIconButton(
            icon: Icons.open_in_new,
            tooltip: 'Open this thread on GitHub',
            onPressed: () => unawaited(openOnTheWeb(address)),
          ),
      ],
    );
  }

  Widget _foot(BuildContext context, ReviewDraft? draft) {
    final spacing = AppSpacing.of(context);
    final change = ref.watch(
      reviewDraftsProvider(
        widget.pull,
      ).select((s) => s.changes[thread.id]),
    );
    final closed = widget.closed;
    final noReply = closed != null
        ? commentsClosedReason(closed)
        : thread.canReply
        ? null
        : 'This account may not reply here.';
    final isChanging = change != null && change.error == null;
    final resolve = thread.isResolved ? 'Reopen' : 'Resolve';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (draft != null) ...[
          CommentComposer(
            draft: draft,
            label: 'Reply to ${thread.comments.first.author}',
            sendLabel: 'Reply',
            focusNode: _composer,
            closed: noReply,
            onLeave: widget.focusNode.requestFocus,
            onSend: () => unawaited(
              _drafts.send(
                draft.id,
                anchor: null,
                commitSha: widget.commitSha,
                token: widget.token,
              ),
            ),
            onDiscard: () {
              _drafts.discard(draft.id);
              widget.focusNode.requestFocus();
            },
          ),
          SizedBox(height: spacing.sm),
        ],
        if (change?.error case final error?) ...[
          ErrorLine('Not changed. $error'),
          SizedBox(height: spacing.xs),
        ],
        Wrap(
          spacing: spacing.sm,
          runSpacing: spacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (draft == null && noReply == null)
              AppButton.secondary(
                label: 'Reply',
                icon: Icons.reply,
                compact: true,
                onPressed: _reply,
              ),
            if (thread.canResolve)
              ProgressButton(
                work: isChanging ? ButtonWork(name: '$resolve…') : null,
                succeeded: change == null,
                child: AppButton.secondary(
                  label: change?.error == null ? resolve : 'Retry',
                  icon: change?.error == null
                      ? (thread.isResolved ? Icons.undo : Icons.check)
                      : Icons.refresh,
                  compact: true,
                  onPressed: isChanging
                      ? null
                      : () => unawaited(
                          _drafts.setResolved(
                            thread,
                            resolved: !thread.isResolved,
                            token: widget.token,
                          ),
                        ),
                ),
              ),
          ],
        ),
        if (draft == null && noReply != null) ...[
          SizedBox(height: spacing.xs),
          ReasonLine(noReply),
        ],
        if (!thread.canResolve) ...[
          SizedBox(height: spacing.xs),
          ReasonLine(
            'Only who opened the pull request and people with write access '
            'can ${resolve.toLowerCase()} this.',
          ),
        ],
      ],
    );
  }
}

String _firstWords(String body) {
  for (final block in parseComment(body)) {
    if (block is CommentText) {
      return block.spans.map((s) => s.text).join().replaceAll('\n', ' ');
    }
    if (block is CommentSuggestion) return 'a suggested change';
  }
  return '';
}

class _State extends StatelessWidget {
  const _State({required this.icon, required this.words, required this.color});

  final IconData icon;
  final String words;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: AppSpacing.of(context).compactIconSize, color: color),
      SizedBox(width: AppSpacing.of(context).xxs),
      Flexible(
        child: Text(
          words,
          style: AppTypography.of(context).captionStrong.copyWith(color: color),
        ),
      ),
    ],
  );
}

class _Comment extends StatelessWidget {
  const _Comment({required this.comment, required this.thread});

  final ReviewThreadComment comment;
  final ReviewThread thread;

  static final _fullDate = DateFormat('EEEE d MMMM yyyy, HH:mm');

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final disc = 20 * MediaQuery.textScalerOf(context).scale(1);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(
          child: Container(
            width: disc,
            height: disc,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: avatarColorFor(comment.author),
              shape: BoxShape.circle,
            ),
            child: Text(
              (comment.author.characters.firstOrNull ?? '?').toUpperCase(),
              style: typography.captionStrong.copyWith(
                color: Colors.white,
                height: 1,
              ),
            ),
          ),
        ),
        SizedBox(width: spacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: spacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    comment.author,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                  Tooltip(
                    message: _fullDate.format(comment.createdAt.toLocal()),
                    child: Text(
                      relativeTime(comment.createdAt, DateTime.now()),
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                  ),
                  if (comment.isPending)
                    _State(
                      icon: Icons.visibility_off_outlined,
                      words: 'In your review, not sent',
                      color: palette.accentWarn,
                    ),
                ],
              ),
              SizedBox(height: spacing.xxs),
              SelectionArea(
                child: CommentBody(body: comment.body, thread: thread),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A new comment being written, or one that waits for the review.
class ReviewDraftView extends ConsumerWidget {
  const ReviewDraftView({
    required this.draft,
    required this.pull,
    required this.token,
    required this.commitSha,
    required this.anchor,
    required this.closed,
    required this.focusNode,
    required this.onLeave,
    super.key,
  });

  final ReviewDraft draft;
  final PullRequestId pull;
  final String token;
  final String commitSha;

  /// Where its lines are now. Null for a whole file, and once they are gone.
  final DiffAnchor? anchor;
  final CommentsClosed? closed;
  final FocusNode focusNode;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final drafts = ref.read(reviewDraftsProvider(pull).notifier);
    final isLost = draft.anchor != null && anchor == null;
    final about = describeAnchor(anchor);
    void discard() {
      drafts.discard(draft.id);
      onLeave();
    }

    final written = isLost
        ? linesOf(draft.diff, draft.anchor!).map((line) => line.content)
        : const <String>[];

    final children = <Widget>[
      if (isLost) ...[
        ReasonLine(
          'The lines this was about, or those around them, have changed: '
          '"${written.join(' ').trim()}". '
          'It can still go on the whole file.',
        ),
        SizedBox(height: spacing.sm),
      ],
    ];
    if (draft.phase == DraftPhase.queued) {
      children.addAll([
        _State(
          icon: Icons.visibility_off_outlined,
          words: 'In your review, not sent: $about',
          color: palette.accentWarn,
        ),
        SizedBox(height: spacing.xxs),
        Text(
          draft.body,
          style: typography.body.copyWith(color: palette.fg0, height: 1.4),
        ),
        SizedBox(height: spacing.sm),
        Wrap(
          spacing: spacing.sm,
          runSpacing: spacing.xs,
          children: [
            AppButton.secondary(
              label: 'Edit',
              icon: Icons.edit_outlined,
              compact: true,
              onPressed: () => drafts.queue(draft.id, queued: false),
            ),
            AppButton.secondary(
              label: 'Discard',
              compact: true,
              onPressed: discard,
            ),
          ],
        ),
      ]);
    } else {
      children.add(
        CommentComposer(
          draft: draft,
          label: 'Comment on $about',
          sendLabel: isLost ? 'Comment on the file' : 'Comment',
          focusNode: focusNode,
          closed: switch (closed) {
            final closed? => commentsClosedReason(closed),
            null => null,
          },
          onLeave: onLeave,
          onQueue: anchor == null
              ? null
              : () {
                  drafts.queue(draft.id, queued: true);
                  onLeave();
                },
          onSend: () => unawaited(
            drafts.send(
              draft.id,
              anchor: anchor,
              commitSha: commitSha,
              token: token,
            ),
          ),
          onDiscard: discard,
        ),
      );
    }
    return ReviewStrip(
      isFocused: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}
