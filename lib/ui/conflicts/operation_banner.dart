import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_frame.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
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
    final spacing = AppSpacing.of(context);
    return Container(
      width: double.infinity,
      color: palette.warnBg,
      padding: spacing.row,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: spacing.xs,
        children: [
          Text(
            stopped.summary,
            style: AppTypography.of(
              context,
            ).bodyStrong.copyWith(color: palette.fg0),
          ),
          _OperationActions(repo: repo, stopped: stopped),
        ],
      ),
    );
  }
}

/// Whether Git still stops where [seen] says, on [head]. When it does not, says
/// so and shows where it is.
Future<bool> isStillStopped(
  ProviderContainer container,
  RepoLocation repo,
  StoppedOperation seen,
  CommitSha? head,
) async {
  final git = container.read(gitReadOperationsProvider);
  final name = seen.label.toLowerCase();
  String why;
  try {
    final now = await git.getStoppedOperation(repo, seen.op);
    (CommitSha?, CommitSha?, CommitSha?) place(StoppedOperation at) =>
        (at.commit, at.onto, at.start);
    if (place(now) == place(seen) &&
        (await git.getStatus(repo)).headSha == head) {
      return true;
    }
    why = place(now) == (null, null, null)
        ? 'the $name shown here is over.'
        : 'the $name moved from where it was shown here.';
    if (now.commit != null) why += ' It now stops at ${now.commitLabel}.';
  } on GitReadException catch (error) {
    why = 'could not read where the $name is: ${error.message}';
  }
  container
      .read(actionFeedbackProvider)
      .showActionFailure('Nothing was done: $why');
  await container.read(actionRunnerProvider).refreshOnly(repo, const {
    RefreshScope.status,
    RefreshScope.branches,
    RefreshScope.sidebar,
    RefreshScope.graph,
    RefreshScope.repoState,
    RefreshScope.workingCopy,
  });
  return false;
}

/// Takes [step] of [stopped], after asking for the ones that drop something.
Future<void> takeOperationStep(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  StoppedOperation stopped,
  OperationStep step,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final head = ref.read(repoStatusProvider(repo)).value?.headSha;
  final drafts = ref.read(conflictDraftsProvider);
  final actions = ref.read(gitActionsControllerProvider);
  final unsaved = drafts.typedIn(repo);
  final question = switch (step) {
    OperationStep.abort => abortQuestion(stopped, unsaved: unsaved),
    OperationStep.skip => skipQuestion(stopped, unsaved: unsaved),
    _ => null,
  };
  if (question != null && !await ask(context, question)) return;
  if (!await isStillStopped(container, repo, stopped, head)) return;
  final result = await actions.operationStep(
    repo,
    stopped,
    step,
    confirmUncovered: (files) async =>
        context.mounted &&
        await confirmUncoveredFiles(context, files) &&
        await isStillStopped(container, repo, stopped, head),
  );
  if (question != null && result.outcome != ActionOutcome.failed) {
    drafts.forgetAll(repo);
  }
}

/// The steps the operation in progress can take now, each with what it does.
class _OperationActions extends ConsumerStatefulWidget {
  const _OperationActions({required this.repo, required this.stopped});
  final RepoLocation repo;
  final StoppedOperation stopped;

  @override
  ConsumerState<_OperationActions> createState() => _OperationActionsState();
}

class _OperationActionsState extends ConsumerState<_OperationActions> {
  bool _busy = false;

  Future<void> _run(OperationStep step) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await takeOperationStep(
        context,
        ref,
        widget.repo,
        widget.stopped,
        step,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: AppSpacing.of(context).xxs,
    children: [
      for (final step in widget.stopped.steps)
        StepWithLine(
          stopped: widget.stopped,
          step: step,
          onPressed: _busy ? null : () => _run(step),
        ),
    ],
  );
}
