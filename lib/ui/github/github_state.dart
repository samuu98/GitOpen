import 'package:flutter/material.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// How something on GitHub is, as an icon and words in one colour.
typedef GitHubState = ({IconData icon, String words, Color color});

GitHubState pullRequestState(PullRequestDetail detail, AppPalette palette) {
  if (detail.isOpen) return openPullRequestState(palette, detail.isDraft);
  if (detail.isMerged) {
    return (
      icon: Icons.merge_type,
      words: 'Merged',
      color: palette.accentRemote,
    );
  }
  return (
    icon: Icons.do_not_disturb_on_outlined,
    words: 'Closed',
    color: palette.accentErr,
  );
}

// The one thing that tells two open pull requests apart.
// ignore: avoid_positional_boolean_parameters
GitHubState openPullRequestState(AppPalette palette, bool isDraft) => isDraft
    ? (icon: Icons.edit_note, words: 'Draft', color: palette.fg2)
    : (icon: Icons.merge_type, words: 'Open', color: palette.onAdded);

/// Null when a commit has no checks.
GitHubState? checksState(CheckSummary checks, AppPalette palette) {
  final CheckSummary(:succeeded, :total, :failed, :pending) = checks;
  return switch (checks.state) {
    CheckState.none => null,
    CheckState.success => (
      icon: Icons.check_circle_outline,
      words: '$succeeded/$total passed',
      color: palette.onAdded,
    ),
    CheckState.failure => (
      icon: Icons.cancel_outlined,
      words: '$failed/$total failed',
      color: palette.accentErr,
    ),
    CheckState.pending => (
      icon: Icons.schedule,
      words: '$pending/$total running',
      color: palette.accentWarn,
    ),
  };
}

/// Of a workflow run, a job or a step.
GitHubState workflowState(
  String status,
  String? conclusion,
  AppPalette palette,
) {
  if (status != 'completed') {
    return (
      icon: Icons.timelapse,
      words: status == 'in_progress' ? 'Running' : 'Waiting',
      color: palette.accentWarn,
    );
  }
  return switch (conclusion) {
    'success' => (
      icon: Icons.check_circle_outline,
      words: 'Passed',
      color: palette.onAdded,
    ),
    'failure' => (
      icon: Icons.cancel_outlined,
      words: 'Failed',
      color: palette.accentErr,
    ),
    'timed_out' => (
      icon: Icons.cancel_outlined,
      words: 'Timed out',
      color: palette.accentErr,
    ),
    'action_required' => (
      icon: Icons.warning_amber,
      words: 'Needs approval',
      color: palette.accentWarn,
    ),
    'cancelled' => (
      icon: Icons.do_not_disturb_on_outlined,
      words: 'Cancelled',
      color: palette.fg2,
    ),
    'skipped' => (
      icon: Icons.skip_next_outlined,
      words: 'Skipped',
      color: palette.fg2,
    ),
    _ => (
      icon: Icons.remove_circle_outline,
      words: 'Ended',
      color: palette.fg2,
    ),
  };
}

class GitHubStateLabel extends StatelessWidget {
  const GitHubStateLabel(this.state, {super.key});

  final GitHubState state;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        state.icon,
        size: AppSpacing.of(context).regularIconSize,
        color: state.color,
      ),
      SizedBox(width: AppSpacing.of(context).xxs),
      Flexible(
        child: Text(
          state.words,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.of(
            context,
          ).captionStrong.copyWith(color: state.color),
        ),
      ),
    ],
  );
}

String runDuration(Duration d) => '${d.inMinutes}m ${d.inSeconds % 60}s';

/// Beside what an action is changing.
class PendingMark extends StatelessWidget {
  const PendingMark({super.key});

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: AppSpacing.of(context).regularIconSize,
    child: CircularProgressIndicator(
      strokeWidth: 2,
      color: AppPalette.of(context).accentCurrent,
    ),
  );
}

/// A row of a list, with a line under it.
class HairlineRow extends StatelessWidget {
  const HairlineRow({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: AppPalette.of(context).border)),
    ),
    child: child,
  );
}
