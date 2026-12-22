import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/checkout_changes_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// Checks out [name] — a local branch, tag, or remote branch — after handling
/// any uncommitted local changes. Remote branches ([isRemote] true) check out
/// as a local tracking branch: an existing local branch with the same short
/// name is reused, otherwise `git checkout --track` creates it.
///
/// Returns true on a successful checkout.
Future<bool> checkoutRef({
  required BuildContext context,
  required WidgetRef ref,
  required RepoLocation repo,
  required String name,
  bool isRemote = false,
  bool isTag = false,
}) async {
  var targetRef = isTag ? 'refs/tags/$name' : name;
  var trackRemote = false;
  if (isRemote) {
    trackRemote = true;
    final read = ref.read(gitReadOperationsProvider);
    if (!await _checkoutTargetExists(
      context,
      ref,
      repo,
      'refs/remotes/$name',
      name,
    )) {
      return false;
    }
    if (!context.mounted) return false;
    try {
      final remotes = await read.getRemotes(repo);
      final remote = remoteNameForBranch(name, remotes.map((r) => r.name));
      if (remote != null) {
        final localName = name.substring(remote.length + 1);
        if (await read.commitExists(repo, 'refs/heads/$localName')) {
          targetRef = localName;
          trackRemote = false;
        }
      }
    } on GitReadException catch (error) {
      if (context.mounted) {
        ref.read(actionFeedbackProvider).showActionFailure(error.message);
      }
      return false;
    }
  }
  if (!context.mounted) return false;
  return safeCheckout(
    context: context,
    ref: ref,
    repo: repo,
    targetRef: targetRef,
    trackRemote: trackRemote,
    detach: isTag,
  );
}

/// Performs the checkout after handling any uncommitted local changes. If the
/// working tree is clean, checks out immediately; if dirty, prompts the user
/// to discard, stash, or keep the changes. The checkout itself goes through
/// [GitActionsController] so failures surface a snackbar and invalidation is
/// consistent with every other action. With [trackRemote], [targetRef] is a
/// remote ref checked out via `git checkout --track`.
///
/// Returns true on a successful checkout.
Future<bool> safeCheckout({
  required BuildContext context,
  required WidgetRef ref,
  required RepoLocation repo,
  required String targetRef,
  bool trackRemote = false,
  bool detach = false,
}) async {
  final exactRef = trackRemote
      ? 'refs/remotes/$targetRef'
      : detach
      ? targetRef
      : 'refs/heads/$targetRef';
  final label = targetRef.startsWith('refs/tags/') && detach
      ? targetRef.substring('refs/tags/'.length)
      : targetRef;
  final read = ref.read(gitReadOperationsProvider);
  if (!await _checkoutTargetExists(context, ref, repo, exactRef, label)) {
    return false;
  }
  final RepoStatus status;
  try {
    status = await read.getStatus(repo);
  } on GitReadException catch (error) {
    if (context.mounted) {
      ref.read(actionFeedbackProvider).showActionFailure(error.message);
    }
    return false;
  }
  final hasChanges = status.entries.any(
    (e) =>
        e.workingTreeState != WorkingFileState.unmodified ||
        e.indexState != WorkingFileState.unmodified,
  );

  CheckoutAction? action;
  if (hasChanges) {
    if (!context.mounted) return false;
    action = await CheckoutChangesDialog.show(context, label);
    if (action == null) return false;
  }

  if (!context.mounted) return false;
  final controller = ref.read(gitActionsControllerProvider);

  if (action == CheckoutAction.discard || action == CheckoutAction.stash) {
    if (!await _checkoutTargetExists(context, ref, repo, exactRef, label)) {
      return false;
    }
    if (!context.mounted) return false;
  }

  switch (action) {
    case CheckoutAction.discard:
      final paths = status.entries
          .where((e) => e.workingTreeState != WorkingFileState.untracked)
          .map((e) => e.path)
          .toList();
      if (paths.isNotEmpty) {
        final result = await ref
            .read(gitWriteOperationsProvider)
            .discardChanges(repo, paths);
        if (result case GitFailure(:final message)) {
          if (context.mounted) {
            ref.read(actionFeedbackProvider).showActionFailure(message);
          }
          return false;
        }
      }
    case CheckoutAction.stash:
      if (!context.mounted) return false;
      final stashRes = await controller.stashSave(
        repo,
        'Auto-stash before checkout to $label',
        includeUntracked: true,
      );
      if (stashRes.outcome != ActionOutcome.success) return false;
    case CheckoutAction.keep:
    case null:
      break;
  }

  if (!context.mounted) return false;
  final result = trackRemote
      ? await controller.checkoutTrack(repo, targetRef)
      : await controller.checkout(repo, targetRef, detach: detach);
  return result.outcome == ActionOutcome.success;
}

Future<bool> _checkoutTargetExists(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  String exactRef,
  String label,
) async {
  String message;
  try {
    if (await ref
        .read(gitReadOperationsProvider)
        .commitExists(repo, exactRef)) {
      return true;
    }
    message = 'Checkout target "$label" no longer exists or is not a commit.';
  } on GitReadException catch (error) {
    message = error.message;
  }
  if (context.mounted) {
    ref.read(actionFeedbackProvider).showActionFailure(message);
  }
  return false;
}
