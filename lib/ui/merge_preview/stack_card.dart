import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/stack_mark.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/merge_preview/preview_words.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// What the update of a stack would do to each of its branches.
class StackCard extends StatefulWidget {
  const StackCard({
    required this.branch,
    required this.preview,
    required this.onConfirm,
    required this.onClose,
    super.key,
  });

  /// The one it was asked for.
  final String branch;
  final AsyncValue<StackPreview> preview;
  final ValueChanged<StackPlan> onConfirm;
  final VoidCallback onClose;

  @override
  State<StackCard> createState() => _StackCardState();
}

class _StackCardState extends State<StackCard> {
  /// Whether the branches take along what their parents dropped.
  bool _keeps = true;

  @override
  Widget build(BuildContext context) {
    final StackCard(:branch, :preview, :onConfirm, :onClose) = widget;
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final without = preview.value?.without;
    final found = _keeps ? preview.value : without ?? preview.value;
    final plan = found?.plan;
    final ready = plan?.canStart ?? false;
    final steps = found?.steps ?? const <StackStepPreview>[];
    final pushed = steps.fold(0, (sum, step) => sum + step.published);
    final title = plan == null || plan.trunk == branch && plan.refusal != null
        ? 'Update the stack of $branch'
        : 'Update the stack on ${plan.trunk}';
    return PreviewFrame(
      label: 'Preview: $title',
      startInside: true,
      onClose: onClose,
      actions: Row(
        children: [
          Expanded(
            child: Magnetic(
              enabled: ready,
              child: AppButton.primary(
                label: 'Update',
                onPressed: ready ? () => onConfirm(plan!) : null,
              ),
            ),
          ),
          SizedBox(width: spacing.sm),
          AppButton.secondary(label: 'Cancel', onPressed: onClose),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: typography.title.copyWith(color: palette.fg0),
          ),
          if (!preview.hasError && plan?.refusal == null) ...[
            const SizedBox(height: 4),
            Text(
              found == null
                  ? 'Working out what changes…'
                  : ready
                  ? _change(steps, pushed)
                  : 'Every branch is already on the tip of its parent',
              style: typography.body.copyWith(
                color: pushed > 0 ? palette.accentWarn : palette.fg2,
                fontWeight: pushed > 0 ? FontWeight.w600 : null,
              ),
            ),
            if (ready)
              Text(
                nothingMovedYet,
                style: typography.meta.copyWith(color: palette.fg2),
              ),
          ],
          if (ready) ...[
            const SizedBox(height: 10),
            for (final (i, step) in steps.indexed)
              _Step(
                number: i + 1,
                preview: step,
                isLast: i == steps.length - 1,
              ),
          ],
          if (without != null)
            ..._dropped(palette, spacing, typography, found!.plan),
          ..._outcome(palette, found),
          if (pushed > 0) ...[
            SizedBox(height: spacing.sm),
            Text(
              'The server keeps the old commits until a force push replaces '
              'them.',
              style: typography.meta.copyWith(color: palette.fg2),
            ),
          ],
          if (ready) ...[
            SizedBox(height: spacing.sm),
            PreviewCommands(
              commands: [
                for (final StackStep(:branch, :parent, :base, :kept)
                    in plan!.steps)
                  [
                    'rebase',
                    if (kept.isNotEmpty) '--interactive',
                    '--onto',
                    parent,
                    if (kept.isEmpty)
                      CommitSha(base).short()
                    else
                      '${CommitSha(kept.first).short()}^',
                    branch,
                  ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// The commits the parents no longer have, and what happens to them.
  List<Widget> _dropped(
    AppPalette palette,
    AppSpacing spacing,
    AppTypography typography,
    StackPlan plan,
  ) {
    final steps = plan.steps.where((step) => step.dropped.isNotEmpty).toList();
    final count = steps.fold(0, (sum, step) => sum + step.dropped.length);
    return [
      for (final StackStep(:parent, :dropped) in steps) ...[
        const SizedBox(height: 10),
        Text(
          '${_keeps ? 'Keeps' : 'Leaves out'} '
          '${countOf(dropped.length, 'commit')} that $parent no longer has: '
          '${dropped.map((commit) => commit.subject).join(', ')}',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: typography.body.copyWith(
            color: _keeps ? palette.fg0 : palette.accentWarn,
          ),
        ),
      ],
      SizedBox(height: spacing.sm),
      SegmentedChoice<bool>(
        label: 'What to do with the commits a parent no longer has',
        options: count == 1
            ? const {true: 'Keep it', false: 'Leave it out'}
            : const {true: 'Keep them', false: 'Leave them out'},
        value: _keeps,
        onChanged: (keeps) => setState(() => _keeps = keeps),
      ),
    ];
  }

  static String _change(List<StackStepPreview> steps, int pushed) {
    final commits = steps.fold(0, (sum, step) => sum + step.commits.length);
    final moves = steps.length == 1 ? '1 branch' : '${steps.length} branches';
    return commits == 0
        ? 'Moves $moves, rewrites no commit'
        : 'Moves $moves, rewrites ${countOf(commits, 'commit')}, '
              '${pushed == 0 ? 'none pushed yet' : '$pushed already pushed'}';
  }

  /// What git would meet on the way, or why it cannot start.
  List<Widget> _outcome(AppPalette palette, StackPreview? found) {
    PreviewStrip warn(String text, [String? more]) => PreviewStrip(
      ground: palette.warnBg,
      ink: palette.accentWarn,
      text: text,
      more: more,
    );

    if (found == null) {
      return [
        if (widget.preview.hasError) ...[
          const SizedBox(height: 10),
          warn(
            'This cannot be worked out: '
            '${errorSentence(widget.preview.error!)}',
          ),
        ],
      ];
    }
    if (found.plan.refusal case final refusal?) {
      return [const SizedBox(height: 10), warn(refusal)];
    }
    if (found.steps.isEmpty) return const [];
    final stop = found.steps
        .where((step) => step.conflicts is ConflictsExpected)
        .firstOrNull;
    final unknown = [
      for (final step in found.steps)
        if (step.conflicts case ConflictsUnknown(:final reason)) reason,
    ].firstOrNull;
    return [
      const SizedBox(height: 10),
      if (stop != null)
        warn(
          conflictWords(stop.conflicts as ConflictsExpected),
          'The update waits at ${stop.step.branch} until you solve '
          'it, then goes on.',
        )
      else if (unknown != null)
        PreviewStrip(
          ground: palette.bg2,
          ink: palette.fg0,
          text: 'Conflicts cannot be foreseen',
          more: unknown,
        )
      else if (found.steps.any((step) => step.conflicts is ConflictsPending))
        PreviewStrip(
          ground: palette.bg2,
          ink: palette.fg2,
          text: 'Looking for conflicts…',
        )
      else
        PreviewStrip(
          ground: palette.addedBg,
          ink: palette.onAdded,
          text: 'No conflicts expected',
        ),
    ];
  }
}

/// One branch: its turn, its name, and what happens to it.
class _Step extends StatelessWidget {
  const _Step({
    required this.number,
    required this.preview,
    required this.isLast,
  });

  final int number;
  final StackStepPreview preview;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final StackStepPreview(:step, :commits, :conflicts) = preview;
    final stops = conflicts is ConflictsExpected;
    final what = step.landed && commits.isEmpty
        ? 'moves to ${step.parent}, which has its changes'
        : commits.isEmpty
        ? 'moves to ${step.parent}'
        : '${countOf(commits.length, 'commit')} onto ${step.parent}';
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StackSegment(isFirst: number == 1, isLast: isLast),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$number. ${step.branch}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                  Text(
                    stops ? '$what, stops for you' : what,
                    style: typography.meta.copyWith(
                      color: stops ? palette.accentWarn : palette.fg2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
