import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The commit a side comes from.
final conflictCommitProvider = FutureProvider.autoDispose
    .family<CommitInfo?, (RepoLocation, CommitSha)>(
      (ref, key) async =>
          (await ref
                  .watch(gitReadOperationsProvider)
                  .getCommits(
                    key.$1,
                    CommitQuery(refSpec: key.$2.value, take: 1),
                  )
                  .toList())
              .firstOrNull,
      retry: (_, _) => null,
    );

/// A side as its card shows it.
@immutable
final class SideLook {
  const SideLook(
    this.side, {
    required this.lane,
    this.isBranch = false,
    this.isRemote = false,
    this.commit,
    this.showDetail = true,
  });

  final ConflictSide side;

  /// The line of the graph it has the colour of.
  final int lane;

  /// Whether the title is the name of a branch, or tag, and gets its sign.
  final bool isBranch;
  final bool isRemote;
  final CommitInfo? commit;

  /// Whether the title needs the detail of [side] to be understood.
  final bool showDetail;

  Color colorIn(AppPalette palette) =>
      palette.lanePalette[lane % palette.lanePalette.length];
}

/// One side of a conflict: whose it is, [child] with what it has, and the
/// button that keeps it.
class ConflictSideCard extends StatelessWidget {
  const ConflictSideCard({
    required this.look,
    required this.child,
    super.key,
    this.kept = false,
    this.onKeep,
    this.tooltip,
  });

  final SideLook look;
  final Widget child;
  final bool kept;
  final VoidCallback? onKeep;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final color = look.colorIn(palette);
    final commit = look.commit;
    return AnimatedContainer(
      duration: AppMotion.of(context).fast,
      padding: EdgeInsets.symmetric(vertical: spacing.md),
      decoration: BoxDecoration(
        color: palette.bg2,
        borderRadius: AppRadii.of(context).panelRadius,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: AppRadii.of(context).panelRadius,
        border: Border.all(
          color: kept ? color : color.withValues(alpha: 0),
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: spacing.md),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(child: _title(context, color)),
                      if (commit != null) ...[
                        SizedBox(width: spacing.sm),
                        Flexible(
                          child: Text(
                            _who(commit),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: typography.body.copyWith(color: palette.fg2),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(width: spacing.sm),
                // The dress of a primary button, not of a selected one: that is
                // for a row, and its ground is too light for this text.
                Semantics(
                  toggled: kept,
                  child: AppButton(
                    kind: kept
                        ? AppButtonKind.primary
                        : AppButtonKind.secondary,
                    compact: true,
                    label: kept ? 'Kept' : 'Keep this',
                    tooltip: tooltip,
                    onPressed: onKeep,
                  ),
                ),
              ],
            ),
          ),
          if (look.showDetail && look.side.detail.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(
                spacing.md,
                spacing.xxs,
                spacing.md,
                0,
              ),
              child: Tooltip(
                message: look.side.detail,
                child: Text(
                  look.side.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: typography.meta.copyWith(color: palette.fg2),
                ),
              ),
            ),
          SizedBox(height: spacing.sm),
          child,
        ],
      ),
    );
  }

  /// "Nora, 3 h ago".
  static String _who(CommitInfo commit) {
    final name = commit.author.name.trim().split(RegExp(r'\s+')).first;
    return '$name, ${relativeTime(commit.author.when, DateTime.now())}';
  }

  Widget _title(BuildContext context, Color color) {
    final palette = AppPalette.of(context);
    if (look.isBranch) {
      return RefSign(
        decoration: RefDecoration(
          name: look.side.title,
          isRemote: look.isRemote,
          isTag: false,
          isCurrent: false,
        ),
        color: color,
      );
    }
    final spacing = AppSpacing.of(context);
    // A commit is a stop on its line, not a sign.
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: spacing.statusIconSize,
          height: spacing.statusIconSize,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: color,
              width: spacing.graph.lineWidth / 2,
            ),
          ),
        ),
        SizedBox(width: spacing.xs),
        Flexible(
          child: Text(
            look.side.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.of(
              context,
            ).bodyStrong.copyWith(color: palette.fg0),
          ),
        ),
      ],
    );
  }
}

/// Two or three cards side by side, or one under the other when [stacked].
class ConflictCards extends StatelessWidget {
  const ConflictCards({required this.stacked, required this.cards, super.key});
  final bool stacked;
  final List<Widget> cards;

  @override
  Widget build(BuildContext context) {
    final gap = AppSpacing.of(context).md;
    return stacked
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap,
            children: cards,
          )
        : IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: gap,
              children: [for (final card in cards) Expanded(child: card)],
            ),
          );
  }
}

/// A button without ground, for what is not the main thing to do.
class QuietButton extends StatelessWidget {
  const QuietButton({
    required this.label,
    required this.onPressed,
    this.tooltip,
    super.key,
  });
  final String label;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return AppInteractiveSurface(
      onTap: onPressed,
      semanticLabel: label,
      tooltip: tooltip,
      height: spacing.compactControlHeight,
      padding: EdgeInsets.symmetric(horizontal: spacing.sm),
      alignment: null,
      hoverColor: AppPalette.of(context).bg3,
      foregroundColor: AppPalette.of(context).fg2,
      child: (context, visual) => Center(
        widthFactor: 1,
        child: Text(
          label,
          style: AppTypography.of(
            context,
          ).body.copyWith(color: visual.foreground),
        ),
      ),
    );
  }
}
