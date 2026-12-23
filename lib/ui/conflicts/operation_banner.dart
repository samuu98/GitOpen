import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Says that an operation waits for the user, above the normal views, while no
/// file is in conflict.
class OperationBanner extends ConsumerWidget {
  const OperationBanner({required this.repo, super.key});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stopped = ref.watch(stoppedOperationProvider(repo)).value;
    final status = ref.watch(repoStatusProvider(repo)).value;
    if (stopped == null || status == null || status.hasConflicts) {
      return const SizedBox.shrink();
    }
    final palette = AppPalette.of(context);
    return Container(
      width: double.infinity,
      color: palette.accentWarn.withValues(alpha: 0.12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        runSpacing: 4,
        children: [
          Text(
            stopped.summary,
            style: TextStyle(color: palette.fg0, fontSize: 12.5),
          ),
          OperationActions(repo: repo, stopped: stopped),
        ],
      ),
    );
  }
}

/// The steps the operation in progress can take now.
class OperationActions extends ConsumerStatefulWidget {
  const OperationActions({
    required this.repo,
    required this.stopped,
    this.hasConflicts = false,
    super.key,
  });
  final RepoLocation repo;
  final StoppedOperation stopped;
  final bool hasConflicts;

  @override
  ConsumerState<OperationActions> createState() => _OperationActionsState();
}

class _OperationActionsState extends ConsumerState<OperationActions> {
  bool _busy = false;

  Future<void> _run(OperationStep step) async {
    final stopped = widget.stopped;
    final question = switch (step) {
      OperationStep.abort => abortQuestion(stopped),
      OperationStep.skip => skipQuestion(stopped),
      _ => null,
    };
    if (question != null && !await ask(context, question)) return;
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(gitActionsControllerProvider)
          .operationStep(
            widget.repo,
            stopped,
            step,
            confirmUncovered: (files) => confirmUncoveredFiles(context, files),
          );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final step in widget.stopped.steps)
          AppButton(
            compact: true,
            kind: step == OperationStep.resume
                ? AppButtonKind.primary
                : AppButtonKind.secondary,
            label: switch (step) {
              OperationStep.resume => 'Continue',
              OperationStep.skip => 'Skip',
              OperationStep.commitEmpty => 'Commit it empty',
              OperationStep.abort => 'Abort',
            },
            onPressed:
                _busy || widget.hasConflicts && step == OperationStep.resume
                ? null
                : () => _run(step),
          ),
      ],
    );
  }
}
