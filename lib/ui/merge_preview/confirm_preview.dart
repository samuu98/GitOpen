import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_words.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// Does what [shown] says, with the actions the app already has. Anything that
/// is not as the card showed it brings the card back instead.
Future<void> confirmPreview(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  BranchPreview shown,
) async {
  // The conflict panel can take the place of the graph, and of [ref], before
  // this ends.
  final previews = ref.read(openPreviewProvider(repo.id).notifier);
  final reader = ref.read(branchPreviewReaderProvider);
  final reads = ref.read(gitReadOperationsProvider);
  final actions = ref.read(gitActionsControllerProvider);
  final feedback = ref.read(actionFeedbackProvider);
  final points = ref.read(restorePointsProvider);
  final request = shown.request;
  final tips = shown.tips!;

  if (await reader.tips(repo, request) != tips) {
    if (!context.mounted) return;
    previews.tellMoved();
    ref
      ..invalidate(branchesProvider(repo))
      ..invalidate(localBranchesProvider(repo))
      ..invalidate(remoteBranchesProvider(repo))
      ..invalidate(branchPreviewProvider((repo, request)));
    return;
  }
  if (!context.mounted) return;
  previews.apply(shown);

  try {
    if (shown.switches) {
      final switched = await safeCheckout(
        context: context,
        ref: ref,
        repo: repo,
        targetRef: request.changed.name,
      );
      if (!switched || !context.mounted) {
        previews.apply(null);
        return;
      }
      // The person may have kept changes that are in the way now.
      final now = await reader.foresee(repo, request).first;
      if (!now.canConfirm) {
        previews.apply(null);
        return;
      }
      if (now.tips?.source != tips.source || now.tips?.target != tips.target) {
        previews.tellMoved();
        return;
      }
    }
    final changed = request.action == PreviewAction.rebase
        ? tips.source
        : tips.target;
    final HistoryState history;
    try {
      history = await reads.getHistory(repo);
    } on GitReadException catch (error) {
      previews.apply(null);
      feedback.showActionFailure(error.message);
      return;
    }
    final branch = request.changed.isLocal ? request.changed.ref : null;
    if (history.head != changed || history.branch != branch) {
      previews.tellMoved();
      return;
    }

    final started = DateTime.now();
    final result = await switch (request.action) {
      PreviewAction.merge => actions.merge(
        repo,
        request.source.ref,
        request.strategy,
      ),
      PreviewAction.rebase => actions.rebase(
        repo,
        request.target.ref,
        history,
      ),
      PreviewAction.cherryPick => actions.cherryPick(repo, tips.source),
    };
    previews.close();
    if (result.outcome != ActionOutcome.success) return;
    final point = request.action == PreviewAction.rebase
        ? switch (await points.list(repo)) {
            GitSuccess(:final value) =>
              value
                  .where(
                    (p) =>
                        p.complete &&
                        p.action.startsWith('Rebase onto') &&
                        !p.createdAt.isBefore(
                          started.subtract(const Duration(seconds: 1)),
                        ),
                  )
                  .firstOrNull,
            GitFailure() => null,
          }
        : null;
    feedback.showActionSuccess(
      doneWords(shown),
      undo: point == null
          ? null
          : () => unawaited(actions.restorePoint(repo, point.id)),
    );
  } on Object {
    previews.close();
    rethrow;
  }
}
