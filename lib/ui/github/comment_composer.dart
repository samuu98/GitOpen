import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/review_drafts.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Where a comment is written. The words are those of [draft]: they stay when
/// this goes out of view, and when GitHub does not take them.
class CommentComposer extends StatelessWidget {
  const CommentComposer({
    required this.draft,
    required this.label,
    required this.sendLabel,
    required this.onSend,
    required this.onDiscard,
    super.key,
    this.onQueue,
    this.closed,
    this.focusNode,
    this.onLeave,
  });

  final ReviewDraft draft;
  final String label;
  final String sendLabel;
  final VoidCallback onSend;
  final VoidCallback onDiscard;

  /// Leaves the comment to the review. Null where a review cannot take it.
  final VoidCallback? onQueue;

  /// Why nothing can be sent any more, when it cannot.
  final String? closed;
  final FocusNode? focusNode;

  /// Gives the focus back to what the comment is about.
  final VoidCallback? onLeave;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final sending = draft.phase == DraftPhase.sending;
    final closed = this.closed;
    final queue = onQueue;
    return ValueListenableBuilder(
      valueListenable: draft.text,
      builder: (context, value, _) {
        final hasText = value.text.trim().isNotEmpty;
        final canSend = hasText && !sending && closed == null;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
              if (canSend) onSend();
            },
            const SingleActivator(LogicalKeyboardKey.escape): ?onLeave,
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Before the keys of the diff around it, which scrolls with them.
              DefaultTextEditingShortcuts(
                child: TextField(
                  key: ValueKey('composer ${draft.id}'),
                  controller: draft.text,
                  focusNode: focusNode,
                  readOnly: sending,
                  minLines: 3,
                  maxLines: 10,
                  style: typography.body.copyWith(color: palette.fg0),
                  decoration: appInputDecoration(context, label: label)
                      .copyWith(
                        alignLabelWithHint: true,
                        helperText: 'Markdown. Ctrl+Enter sends.',
                        helperStyle: typography.meta.copyWith(
                          color: palette.fg2,
                        ),
                      ),
                ),
              ),
              if (draft.error case final error?) ...[
                SizedBox(height: spacing.xs),
                ErrorLine('Not sent. $error'),
              ],
              if (closed != null) ...[
                SizedBox(height: spacing.xs),
                ReasonLine(closed),
              ],
              SizedBox(height: spacing.sm),
              Wrap(
                spacing: spacing.sm,
                runSpacing: spacing.sm,
                children: [
                  if (closed == null)
                    ProgressButton(
                      work: sending ? const ButtonWork(name: 'Sending') : null,
                      succeeded: false,
                      child: AppButton.secondary(
                        label: draft.error == null ? sendLabel : 'Retry',
                        icon: draft.error == null
                            ? Icons.send_outlined
                            : Icons.refresh,
                        compact: true,
                        onPressed: canSend ? onSend : null,
                      ),
                    ),
                  if (queue != null && closed == null)
                    AppButton.secondary(
                      label: 'Add to review',
                      tooltip: 'Sent with the review, not now',
                      compact: true,
                      onPressed: canSend ? queue : null,
                    ),
                  AppButton.secondary(
                    label: hasText ? 'Discard' : 'Cancel',
                    compact: true,
                    onPressed: sending ? null : onDiscard,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// What went wrong, said also to screen readers.
class ErrorLine extends StatelessWidget {
  const ErrorLine(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => _IconLine(
    icon: Icons.error_outline,
    color: AppPalette.of(context).accentErr,
    message: message,
    isLive: true,
  );
}

/// Why something is not offered.
class ReasonLine extends StatelessWidget {
  const ReasonLine(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => _IconLine(
    icon: Icons.lock_outline,
    color: AppPalette.of(context).fg2,
    message: message,
  );
}

class _IconLine extends StatelessWidget {
  const _IconLine({
    required this.icon,
    required this.color,
    required this.message,
    this.isLive = false,
  });

  final IconData icon;
  final Color color;
  final String message;
  final bool isLive;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return Semantics(
      liveRegion: isLive,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: spacing.regularIconSize, color: color),
          SizedBox(width: spacing.xs),
          Expanded(
            child: Text(
              message,
              style: AppTypography.of(context).body.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
