import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_words.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// Does what [shown] says, with the actions the app already has. Anything that
/// is not as the card showed it brings the card back instead. [sign] is for the
/// commits of an addition.
Future<void> confirmPreview(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  OpenPreview open,
  BranchPreview shown, {
  bool sign = false,
  VoidCallback? onSuccess,
}) async {
  // The conflict panel can take the place of the graph, and of [ref], before
  // this ends.
  final adds = shown.request.action == PreviewAction.addTo;
  final previews = ref.read(
    (adds ? openAdditionProvider : openPreviewProvider)(repo.id).notifier,
  );
  final reader = ref.read(branchPreviewReaderProvider);
  final reads = ref.read(gitReadOperationsProvider);
  final actions = ref.read(gitActionsControllerProvider);
  final feedback = ref.read(actionFeedbackProvider);
  final request = shown.request;
  final tips = shown.tips!;

  var current = open;
  if (!previews.isCurrent(current) || open.request != request) return;
  final latest = await reader.tips(repo, request);
  if (!context.mounted || !previews.isCurrent(current)) return;
  if (latest != tips) {
    previews.tellMoved();
    ref
      ..invalidate(branchesProvider(repo))
      ..invalidate(localBranchesProvider(repo))
      ..invalidate(remoteBranchesProvider(repo))
      ..invalidate(branchPreviewProvider((repo, request)));
    return;
  }
  try {
    if (shown.switches) {
      current = previews.apply(shown);
      final switched = await safeCheckout(
        context: context,
        ref: ref,
        repo: repo,
        targetRef: request.changed.name,
      );
      if (!previews.isCurrent(current)) return;
      if (!switched || !context.mounted) {
        previews.apply(null);
        return;
      }
      // The person may have kept changes that are in the way now.
      final now = await reader.foresee(repo, request).first;
      if (!previews.isCurrent(current)) return;
      if (!now.canConfirm) {
        previews.apply(null);
        return;
      }
      if (now.tips?.source != tips.source || now.tips?.target != tips.target) {
        previews.tellMoved();
        return;
      }
    }
    final changed = request.changed == request.source
        ? tips.source
        : tips.target;
    final HistoryState history;
    try {
      history = await reads.getHistory(repo);
    } on GitReadException catch (error) {
      if (!previews.isCurrent(current)) return;
      if (shown.switches) previews.apply(null);
      feedback.showActionFailure(error.message);
      return;
    }
    if (!previews.isCurrent(current)) return;
    if (!context.mounted) {
      if (shown.switches) previews.apply(null);
      return;
    }
    final branch = adds
        ? tips.branch
        : request.changed.isLocal
        ? request.changed.ref
        : null;
    if (history.head != changed || history.branch != branch) {
      previews.tellMoved();
      return;
    }

    if (!shown.switches) current = previews.apply(shown);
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
      PreviewAction.addTo => actions.addToCommit(
        repo,
        tips.target,
        sign: sign,
      ),
    };
    if (previews.isCurrent(current)) {
      if (context.mounted && result.outcome == ActionOutcome.success) {
        onSuccess?.call();
      }
      previews.close();
    }
    if (result.outcome != ActionOutcome.success) return;
    feedback.showActionSuccess(
      doneWords(shown),
      operation: result.operationId,
    );
  } on Object {
    if (previews.isCurrent(current)) previews.close();
    rethrow;
  }
}
