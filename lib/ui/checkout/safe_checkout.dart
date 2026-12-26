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
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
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
  if (!await _checkoutTargetExists(context, ref, repo, exactRef, label)) {
    return false;
  }
  if (!context.mounted) return false;
  final controller = ref.read(gitActionsControllerProvider);
  return _leaveCurrent(
    context: context,
    ref: ref,
    repo: repo,
    label: label,
    target: exactRef,
    targetExists: () =>
        _checkoutTargetExists(context, ref, repo, exactRef, label),
    checkout: (discard) => trackRemote
        ? controller.checkoutTrack(
            repo,
            targetRef,
            discard: discard,
            confirmUncovered: (files) => confirmUncoveredFiles(context, files),
          )
        : controller.checkout(
            repo,
            targetRef,
            detach: detach,
            discard: discard,
            confirmUncovered: (files) => confirmUncoveredFiles(context, files),
          ),
  );
}

/// Fetches GitHub PR [number] and checks it out as `pr/<number>`, which only
/// ever moves forward. When that would leave commits behind, offers a new
/// branch instead.
///
/// Returns true when the pull request is checked out.
Future<bool> checkoutPullRequest({
  required BuildContext context,
  required WidgetRef ref,
  required RepoLocation repo,
  required int number,
}) async {
  final controller = ref.read(gitActionsControllerProvider);
  final feedback = ref.read(actionFeedbackProvider);
  final fetched = await controller.fetchPullRequest(context, repo, number);
  if (fetched.outcome != ActionOutcome.success || !context.mounted) {
    return false;
  }
  var request = await _valueOrReport(
    ref,
    ref.read(gitActionsServiceProvider).resolvePullRequest(repo, number),
  );
  if (request == null || !context.mounted) return false;
  if (request.worktree case final path?) {
    feedback.showActionFailure(
      '"${request.branch}" is checked out in the worktree $path. Nothing was '
      'changed. Open that folder to update it.',
    );
    return false;
  }
  if (request.ownCommits) {
    final confirmed = await ConfirmDialog.show(
      context,
      title: 'Check out as "${request.freeName}"?',
      body:
          '"${request.branch}" has commits that are not in pull request '
          '#$number now. It stays as it is, and the pull request gets the '
          'new branch "${request.freeName}".',
      confirmLabel: 'Create branch',
    );
    if (!confirmed || !context.mounted) return false;
    request = request.onNewBranch();
  }
  if (request.isCurrent) {
    if (request.tip == request.sha) {
      feedback.showActionSuccess('${request.branch} is up to date');
      return true;
    }
    final result = await controller.checkoutPullRequest(repo, request);
    if (result case ActionResult(inTheWay: _?, :final message?)) {
      feedback.showActionFailure(message);
    }
    return result.outcome == ActionOutcome.success;
  }
  final chosen = request;
  return _leaveCurrent(
    context: context,
    ref: ref,
    repo: repo,
    label: chosen.branch,
    target: chosen.sha,
    targetExists: () async => true,
    checkout: (discard) => controller.checkoutPullRequest(
      repo,
      chosen,
      discard: discard,
      confirmUncovered: (files) => confirmUncoveredFiles(context, files),
    ),
  );
}

/// The value of [read], or null after showing why there is none.
Future<T?> _valueOrReport<T>(WidgetRef ref, Future<GitResult<T>> read) async {
  final feedback = ref.read(actionFeedbackProvider);
  switch (await read) {
    case GitFailure(:final message):
      feedback.showActionFailure(message);
      return null;
    case GitSuccess(:final value):
      return value;
  }
}

/// Whether [entries] are all new files, none of them where [target] has
/// something: a switch leaves them alone.
Future<bool> _staysOutOfTheWay(
  GitReadOperations git,
  RepoLocation repo,
  List<WorkingFileEntry> entries,
  String target,
) async {
  if (entries.any((e) => e.workingTreeState != WorkingFileState.untracked)) {
    return false;
  }
  try {
    final tip = await git
        .getCommits(repo, CommitQuery(refSpec: target, take: 1))
        .toList();
    if (tip.isEmpty) return false;
    final there = await git.getFileTree(
      repo,
      tip.single.sha,
      '',
      recursive: true,
    );
    // A new folder is one entry, and ends with a slash. The disk of Windows
    // makes no difference between Menu.txt and menu.txt.
    final files = {for (final file in there) file.fullPath.toLowerCase()};
    final taken = {...files};
    for (final path in files) {
      for (var i = path.indexOf('/'); i >= 0; i = path.indexOf('/', i + 1)) {
        taken.add(path.substring(0, i));
      }
    }
    return !entries.any((entry) {
      final path = entry.path.toLowerCase();
      if (taken.contains(
        path.endsWith('/') ? path.substring(0, path.length - 1) : path,
      )) {
        return true;
      }
      // A file of the target can be where the new one has a folder.
      for (var i = path.indexOf('/'); i >= 0; i = path.indexOf('/', i + 1)) {
        if (files.contains(path.substring(0, i))) return true;
      }
      return false;
    });
  } on GitReadException {
    return false;
  }
}

/// Whether [path] is what [entry] is about, or in the new folder it is about.
bool _holds(WorkingFileEntry entry, String path) =>
    entry.path == path ||
    entry.oldPath == path ||
    entry.path.endsWith('/') && path.startsWith(entry.path);

/// Settles the uncommitted changes with the user, then runs [checkout] of
/// [target]. When git refuses to keep them, asks again.
Future<bool> _leaveCurrent({
  required BuildContext context,
  required WidgetRef ref,
  required RepoLocation repo,
  required String label,
  required String target,
  required Future<bool> Function() targetExists,
  required Future<ActionResult> Function(DiscardSelection? discard) checkout,
}) async {
  final read = ref.read(gitReadOperationsProvider);
  // What asked may be gone by the time git refuses.
  final feedback = ref.read(actionFeedbackProvider);
  final RepoStatus status;
  try {
    status = await read.getStatus(repo);
  } on GitReadException catch (error) {
    if (context.mounted) {
      ref.read(actionFeedbackProvider).showActionFailure(error.message);
    }
    return false;
  }
  final changed = [
    for (final e in status.entries)
      if (e.workingTreeState != WorkingFileState.unmodified ||
          e.indexState != WorkingFileState.unmodified)
        e,
  ];

  Future<CheckoutAction?> ask({List<String>? inTheWay}) async {
    if (!context.mounted) return null;
    final undiscardable = await _valueOrReport(
      ref,
      ref.read(gitWriteOperationsProvider).undiscardablePaths(repo),
    );
    if (undiscardable == null || !context.mounted) return null;
    return CheckoutChangesDialog.show(
      context,
      label,
      changed: {for (final entry in changed) entry.path}.toList(),
      undiscardable: undiscardable,
      inTheWay: inTheWay,
    );
  }

  var action = CheckoutAction.keep;
  if (changed.isNotEmpty &&
      !await _staysOutOfTheWay(read, repo, changed, target)) {
    final chosen = await ask();
    if (chosen == null) return false;
    action = chosen;
  }

  if (!context.mounted) return false;
  if (action == CheckoutAction.keep) {
    final result = await checkout(null);
    final inTheWay = result.inTheWay;
    if (inTheWay == null) return result.outcome == ActionOutcome.success;
    if (!context.mounted) {
      feedback.showActionFailure(result.message!);
      return false;
    }
    // Neither a stash nor a discard moves a file that git ignores.
    final staying = [
      for (final path in inTheWay)
        if (!changed.any((entry) => _holds(entry, path))) path,
    ];
    if (staying.isNotEmpty) {
      feedback.showActionFailure(
        'Nothing has moved. "$label" has its own '
        '${staying.length == 1 ? 'copy of this file' : 'copies of these files'}'
        ', which would replace what is here:\n'
        '${shortList(staying, separator: '\n')}\n'
        'Move or rename ${staying.length == 1 ? 'it' : 'them'} first.',
      );
      return false;
    }
    final chosen = await ask(inTheWay: inTheWay);
    if (chosen == null || !context.mounted) return false;
    action = chosen;
  }

  final controller = ref.read(gitActionsControllerProvider);

  if (!await targetExists()) return false;
  if (!context.mounted) return false;

  DiscardSelection? discard;
  switch (action) {
    case CheckoutAction.discard:
      discard = await _valueOrReport(
        ref,
        ref.read(gitWriteOperationsProvider).selectDiscard(repo),
      );
      if (discard == null || !context.mounted) return false;
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Discard and switch to "$label"?',
        body: [
          if (discard.restored.isNotEmpty)
            'Back to the last commit:\n${discard.restored.keys.join('\n')}',
          if (discard.deleted.isNotEmpty)
            'Deleted:\n${discard.deleted.keys.join('\n')}',
          restorePointNote,
        ].join('\n\n'),
        // It was held already to come here.
        confirmLabel: 'Discard and switch',
        dangerous: true,
      );
      if (!confirmed) return false;
    case CheckoutAction.stash:
      if (!context.mounted) return false;
      final stashRes = await controller.stashSave(
        repo,
        'Auto-stash before checkout to $label',
        includeUntracked: true,
      );
      if (stashRes.outcome != ActionOutcome.success) return false;
      if (!context.mounted) {
        feedback.showActionFailure(_leftInStash(label), repo: repo);
        return false;
      }
    case CheckoutAction.keep:
      break;
  }

  if (!context.mounted) return false;
  final result = await checkout(discard);
  if (result case ActionResult(inTheWay: _?, :final message?)) {
    feedback.showActionFailure(message, repo: repo);
  }
  if (action == CheckoutAction.stash &&
      result.outcome != ActionOutcome.success) {
    if (!context.mounted || !isOnScreen(context, repo)) {
      feedback.showActionFailure(_leftInStash(label), repo: repo);
    } else {
      await _offerStashBack(context, ref, repo, label);
    }
  }
  if (result.restorePoint case final id? when context.mounted) {
    final restore = await ConfirmDialog.show(
      context,
      title: 'Restore the discarded changes?',
      body:
          'The switch to "$label" did not happen, but changes were already '
          'discarded. Restoring brings them back as they were.',
      confirmLabel: 'Restore',
    );
    if (restore) await controller.restorePoint(repo, id);
  }
  return result.outcome == ActionOutcome.success;
}

String _leftInStash(String label) =>
    'The switch to "$label" did not happen. Your changes are in the stash '
    '"Auto-stash before checkout to $label".';

/// Offers the changes that were put away for a switch that did not happen.
Future<void> _offerStashBack(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  String label,
) async {
  final wanted = await ConfirmDialog.show(
    context,
    title: 'Bring back your changes?',
    body:
        '${_leftInStash(label)} Bringing them back puts them in the files '
        'again.',
    confirmLabel: 'Bring back',
  );
  if (!wanted || !context.mounted) return;
  try {
    final stashes = await ref.read(gitReadOperationsProvider).getStashes(repo);
    if (!context.mounted) return;
    final own = stashes.where(
      (s) => s.message.endsWith('Auto-stash before checkout to $label'),
    );
    if (own.isEmpty) return;
    await ref
        .read(gitActionsControllerProvider)
        .stashPop(context, repo, own.first);
  } on GitReadException catch (error) {
    if (context.mounted) {
      ref.read(actionFeedbackProvider).showActionFailure(error.message);
    }
  }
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
