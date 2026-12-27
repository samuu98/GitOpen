import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/lost_work.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stash_safety_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/checkout_changes_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_action_bridges.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/git/stack_push.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/sidebar/remotes_section.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

Future<bool> confirmForcePush(BuildContext context, ForcePushTarget target) {
  final replaced = target.expected?.substring(0, 7);
  return ConfirmDialog.show(
    context,
    title: 'Force push?',
    body:
        'This replaces the branch "${target.destination}" on '
        '"${target.remote}" '
        '(${target.urls.map(redactSecrets).join(', ')}) with your '
        'branch "${target.branch}" at '
        '${target.sha.substring(0, 7)}.\n\n'
        '${replaced == null ? 'The commit it replaces is not known '
                  'here, so nothing is pushed if the server already '
                  'has this branch.' : 'The server branch was last '
                  'seen at $replaced. If it has commits your branch '
                  'does not know, you are asked again.'}',
    confirmLabel: 'Force push',
    hold: true,
  );
}

/// Exposes [GitActionsController] — the single UI entry point for git actions.
final gitActionsControllerProvider = Provider<GitActionsController>(
  GitActionsController.new,
);

/// Pending key shared by the actions on restore points, so one runs at a time.
const restorePointActionKey = 'restore-point';

/// Thin UI adapter over the pure [GitActionsService].
///
/// It is the one place that turns a git action into UI effects: it supplies
/// the [AuthPrompt] (account-switcher dialog + repo binding) and [ProgressSink]
/// (operations notifier → toast/activity panel) the service needs, then applies
/// the returned [ActionResult] — invalidating the mapped providers and showing
/// a snackbar for any message. Every widget *and* the F5 shortcut funnel
/// through here, so behaviour (incl. auth-retry) is identical everywhere.
class GitActionsController {
  GitActionsController(this._ref);
  final Ref _ref;

  Future<bool> _hasRemote(RepoLocation repo) async {
    try {
      return await _ref.read(repoGlanceReaderProvider).hasRemote(repo);
    } on Object {
      // Let the operation report a repository that could not be read.
      return true;
    }
  }

  /// `git fetch` with progress + auth-retry.
  Future<ActionResult> fetch(BuildContext context, RepoLocation repo) async {
    if (!await _hasRemote(repo)) {
      // The key is pressed to see what is new too.
      return _runLocal(
        repo,
        key: 'fetch',
        scopes: _refScopes,
        () async => const ActionResult(
          ActionOutcome.success,
          message: 'Nothing to fetch: this repository has no remote',
          severity: MessageSeverity.success,
        ),
      );
    }
    if (!context.mounted) return const ActionResult(ActionOutcome.failed);
    return _run(
      context,
      repo,
      key: 'fetch',
      scopes: _refScopes,
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .fetch(repo, prompt: prompt, progress: progress),
    );
  }

  /// `git pull` using the user's configured default strategy.
  Future<ActionResult> pull(
    BuildContext context,
    RepoLocation repo, {
    PullSource? from,
    Future<({PullSource? from})?> Function()? confirm,
  }) async {
    if (!await _hasRemote(repo)) {
      _ref.read(actionFeedbackProvider).showActionSuccess(
        'Nothing to pull. This repository has no remote.',
      );
      return const ActionResult(ActionOutcome.success);
    }
    if (!context.mounted || !isOnScreen(context, repo)) {
      return const ActionResult(ActionOutcome.failed);
    }
    var source = from;
    if (confirm != null) {
      final chosen = await confirm();
      if (chosen == null || !context.mounted || !isOnScreen(context, repo)) {
        return const ActionResult(ActionOutcome.failed);
      }
      source = chosen.from;
    }
    final settings = _ref.read(appSettingsProvider);
    final strategy = switch (settings.defaultPullStrategy) {
      DefaultPullStrategy.ffOnly => PullStrategy.ffOnly,
      DefaultPullStrategy.merge => PullStrategy.merge,
      DefaultPullStrategy.rebase => PullStrategy.rebase,
    };
    return _run(
      context,
      repo,
      key: source == null
          ? 'pull'
          : 'pull:${source.branch}:${source.remote}:${source.ref}',
      scopes: _fullScopes,
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .pull(
            repo,
            strategy,
            from: source,
            prompt: prompt,
            progress: progress,
            askToStash: (paths) async {
              if (!context.mounted || !isOnScreen(context, repo)) return false;
              final choice = await CheckoutChangesDialog.show(
                context,
                repo.displayName,
                changed: paths,
                pulling: true,
              );
              return choice == CheckoutAction.stash &&
                  context.mounted &&
                  isOnScreen(context, repo);
            },
            chooseRewrite: (start, incoming) async {
              if (!context.mounted || !isOnScreen(context, repo)) return null;
              final name = start.source.replaceFirst('refs/heads/', '');
              final choice = await showDialog<PullStrategy>(
                context: context,
                builder: (ctx) => AppDialog(
                  title: '${start.remote}/$name was rewritten',
                  content: Text(
                    'Your branch still has commits that the server dropped '
                    'or changed. '
                    '${switch (incoming) {
                      0 => 'Nothing new comes in. ',
                      1 => '1 commit comes in. ',
                      _ => '$incoming commits come in. ',
                    }}'
                    'A merge keeps the old versions too. A rebase puts only '
                    'your own commits on top of the new ones.',
                    style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                      color: AppPalette.of(ctx).fg0,
                    ),
                  ),
                  actions: [
                    AppButton.secondary(
                      label: 'Cancel',
                      onPressed: () => Navigator.pop(ctx),
                    ),
                    AppButton.secondary(
                      label: 'Merge',
                      onPressed: () => Navigator.pop(ctx, PullStrategy.merge),
                    ),
                    AppButton.primary(
                      label: 'Rebase',
                      onPressed: () => Navigator.pop(ctx, PullStrategy.rebase),
                    ),
                  ],
                ),
              );
              return context.mounted && isOnScreen(context, repo)
                  ? choice
                  : null;
            },
          ),
      busyLabel: 'Pulling…',
    );
  }

  Future<bool> _confirmUnknown(
    BuildContext context,
    ForcePushTarget target,
    UnknownCommits commits,
  ) async {
    if (!context.mounted) return false;
    final UnknownCommits(:count, :first) = commits;
    final list = [
      ...first,
      if (count > first.length) 'and ${count - first.length} more',
    ].join('\n');
    return ConfirmDialog.show(
      context,
      title: 'Remove commits from the server?',
      body:
          '"${target.destination}" on "${target.remote}" has '
          '${count == 1 ? '1 commit' : '$count commits'} your branch '
          '"${target.branch}" does not know. A colleague can have pushed '
          'them, or you did, before the branch was created again or its '
          'history was cleaned. The force push removes them from the '
          'server branch:\n\n$list',
      confirmLabel: 'Remove them',
      hold: true,
    );
  }

  /// Force-pushes the [target] the user confirmed, and asks a second time
  /// before that removes commits the branch does not know.
  Future<ActionResult> forcePush(
    BuildContext context,
    RepoLocation repo,
    ForcePushTarget target,
  ) {
    return _run(
      context,
      repo,
      key: 'push:force',
      scopes: _refScopes,
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .forcePush(
            repo,
            target,
            confirmUnknown: (commits) =>
                _confirmUnknown(context, target, commits),
            prompt: prompt,
            progress: progress,
          ),
    );
  }

  /// The same for each of [targets], one after the other, until one fails.
  Future<ActionResult> forcePushAll(
    BuildContext context,
    RepoLocation repo,
    List<ForcePushTarget> targets,
  ) => _run(
    context,
    repo,
    key: 'push:force',
    scopes: _refScopes,
    (prompt, progress) async {
      var result = const ActionResult(ActionOutcome.success);
      for (final target in targets) {
        // The last one is finished when the views show it.
        if (result.operationId case final id?) {
          _ref.read(operationsProvider.notifier).finishSuccess(id);
        }
        result = await _ref
            .read(gitActionsServiceProvider)
            .forcePush(
              repo,
              target,
              confirmUnknown: (commits) =>
                  _confirmUnknown(context, target, commits),
              prompt: prompt,
              progress: progress,
            );
        if (result.outcome != ActionOutcome.success) break;
      }
      return result;
    },
  );

  /// `git push` with progress + auth-retry; the optional knobs mirror
  /// [GitActionsService.push] (single ref, --tags).
  Future<ActionResult> push(
    BuildContext context,
    RepoLocation repo, {
    String? remote,
    String? branch,
    bool pushTags = false,
    Future<bool> Function(ForcePushTarget?, int?)? confirm,
    Future<void> Function(PullSource)? onPull,
  }) async {
    ForcePushTarget? target;
    if (!pushTags) {
      final firstPush = remote == null && !await _hasRemote(repo);
      if (firstPush) {
        if (!context.mounted ||
            !isOnScreen(context, repo) ||
            !(ModalRoute.of(context)?.isCurrent ?? true) ||
            !await addRemote(context, null, repo, forPush: true) ||
            !context.mounted ||
            !isOnScreen(context, repo)) {
          return const ActionResult(ActionOutcome.failed);
        }
      }
      final resolved = await _ref
          .read(gitActionsServiceProvider)
          .resolveForcePush(repo, branch: branch, to: remote);
      if (resolved is GitSuccess<ForcePushTarget>) target = resolved.value;
      int? ahead;
      var behind = 0;
      if (target != null && target.expected != null) {
        try {
          final counts = await _ref
              .read(gitReadOperationsProvider)
              .countDivergence(
                repo,
                CommitSha(target.expected!),
                CommitSha(target.sha),
              );
          behind = counts.left;
          ahead = counts.right;
        } on GitReadException {
          // Git will check the destination when it receives the push.
        }
      }
      if (!context.mounted ||
          !isOnScreen(context, repo) ||
          !(ModalRoute.of(context)?.isCurrent ?? true)) {
        return const ActionResult(ActionOutcome.failed);
      }
      if (behind > 0) {
        await _recoverPush(context, repo, target!, onPull, behind: behind);
        return const ActionResult(ActionOutcome.failed);
      }
      if (firstPush && resolved is GitFailure<ForcePushTarget>) {
        _ref.read(actionFeedbackProvider).showActionFailure(
          resolved.message,
          repo: repo,
        );
        return const ActionResult(ActionOutcome.failed);
      }
      if (firstPush &&
          confirm == null &&
          target != null &&
          _ref.read(appSettingsProvider).confirmPushPull &&
          !await ConfirmDialog.show(
            context,
            title: 'Push to ${target.remote}?',
            body: 'This sends "${target.branch}" to ${target.remote}.',
            confirmLabel: 'Push',
          )) {
        return const ActionResult(ActionOutcome.failed);
      }
      if (confirm != null && !await confirm(target, ahead)) {
        return const ActionResult(ActionOutcome.failed);
      }
      if (!context.mounted || !isOnScreen(context, repo)) {
        return const ActionResult(ActionOutcome.failed);
      }
    }
    final result = await _run(
      context,
      repo,
      key: 'push:${remote ?? ''}/${branch ?? ''}',
      scopes: _refScopes,
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .push(
            repo,
            remote: remote,
            branch: branch,
            pushTags: pushTags,
            prompt: prompt,
            progress: progress,
          ),
    );
    if (result.pushRejected &&
        target != null &&
        context.mounted &&
        isOnScreen(context, repo)) {
      await _recoverPush(context, repo, target, onPull);
    }
    return result;
  }

  Future<void> _recoverPush(
    BuildContext context,
    RepoLocation repo,
    ForcePushTarget target,
    Future<void> Function(PullSource)? onPull, {
    int? behind,
  }) async {
    final name = '${target.remote}/${target.destination}';
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AppDialog(
        title: behind == null
            ? 'The server refused the push'
            : 'The server will refuse this push',
        content: Text(
          '$name has ${behind == null
              ? 'commits'
              : behind == 1
              ? '1 commit'
              : '$behind commits'} '
          'missing from "${target.branch}". '
          'Pull to bring in changes from $name. '
          'Force push can remove commits from $name.',
          style: Theme.of(
            ctx,
          ).textTheme.bodyMedium?.copyWith(color: AppPalette.of(ctx).fg0),
        ),
        actions: [
          AppButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.pop(ctx),
          ),
          AppButton.secondary(
            label: 'Force push',
            onPressed: () => Navigator.pop(ctx, 'force'),
          ),
          AppButton.primary(
            label: 'Pull',
            onPressed: () => Navigator.pop(ctx, 'pull'),
          ),
        ],
      ),
    );
    if (!context.mounted || !isOnScreen(context, repo)) return;
    if (choice == 'pull') {
      final from = (
        branch: target.branch,
        remote: target.remote,
        ref: target.ref,
      );
      if (onPull != null) {
        await onPull(from);
      } else {
        await pull(context, repo, from: from);
      }
    } else if (choice == 'force') {
      var confirmedTarget = target;
      if (behind == null) {
        final fetched = await fetchRemote(context, repo, target.remote);
        if (fetched.outcome != ActionOutcome.success) return;
        final now = await _ref
            .read(gitActionsServiceProvider)
            .resolveForcePush(
              repo,
              branch: target.named ? target.branch : null,
              to: target.explicitRemote ? target.remote : null,
            );
        if (now is! GitSuccess<ForcePushTarget> ||
            now.value.branch != target.branch ||
            now.value.sha != target.sha ||
            now.value.remote != target.remote ||
            now.value.ref != target.ref) {
          _ref
              .read(actionFeedbackProvider)
              .showActionFailure(
                'The push destination or branch changed. Try again.',
              );
          return;
        }
        confirmedTarget = now.value;
      }
      if (context.mounted &&
          isOnScreen(context, repo) &&
          await confirmForcePush(context, confirmedTarget) &&
          context.mounted &&
          isOnScreen(context, repo)) {
        await forcePush(context, repo, confirmedTarget);
      }
    }
  }

  /// `git push <remote> <tag>` with progress + auth-retry.
  Future<ActionResult> pushTag(
    BuildContext context,
    RepoLocation repo,
    String tagName, {
    String? remote,
  }) {
    return _run(
      context,
      repo,
      key: 'push-tag:$tagName',
      scopes: _tagScopes,
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .pushTag(
            repo,
            tagName,
            remote: remote,
            prompt: prompt,
            progress: progress,
          ),
    );
  }

  /// `git fetch <remote>` with progress + auth-retry.
  Future<ActionResult> fetchRemote(
    BuildContext context,
    RepoLocation repo,
    String remoteName,
  ) {
    return _run(
      context,
      repo,
      key: 'fetch:$remoteName',
      scopes: _refScopes,
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .fetchRemote(repo, remoteName, prompt: prompt, progress: progress),
    );
  }

  /// Updates the submodule at [path], and clones it first with [init]. Asks
  /// before it leaves commits that nothing else has.
  Future<ActionResult> updateSubmodule(
    BuildContext context,
    RepoLocation repo,
    String path, {
    required bool init,
  }) {
    return _run(
      context,
      repo,
      key: 'submodule-update:$path',
      scopes: const {RefreshScope.sidebar, RefreshScope.status},
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .updateSubmodule(
            repo,
            path,
            init: init,
            confirmKeep: (work) => _confirmKeep(context, path, work),
            prompt: prompt,
            progress: progress,
          ),
    );
  }

  Future<bool> _confirmKeep(
    BuildContext context,
    String path,
    SubmoduleWork work,
  ) async {
    if (!context.mounted) return false;
    final one = work.count == 1;
    return ConfirmDialog.show(
      context,
      title: 'Update the submodule?',
      body:
          '"$path" stands on ${one ? '1 commit' : '${work.count} commits'} '
          'that none of its branches or remotes has. The update leaves '
          '${one ? 'it' : 'them'}, so ${one ? 'it is' : 'they are'} kept on '
          'a new branch in the submodule, "${work.branch}".',
      confirmLabel: '${one ? 'Keep it' : 'Keep them'} and update',
    );
  }

  /// Fetches GitHub PR [number] without moving a local branch.
  Future<ActionResult> fetchPullRequest(
    BuildContext context,
    RepoLocation repo,
    int number,
  ) {
    return _run(
      context,
      repo,
      key: 'pr-fetch:$number',
      scopes: const {},
      (prompt, progress) => _ref
          .read(gitActionsServiceProvider)
          .fetchPullRequest(
            repo,
            number,
            prompt: prompt,
            progress: progress,
          ),
    );
  }

  /// Checks out the branch of a fetched pull request.
  Future<ActionResult> checkoutPullRequest(
    RepoLocation repo,
    PullRequestCheckout request, {
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _runLocal(
    repo,
    key: 'checkout:${request.branch}',
    scopes: _fullScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .checkoutPullRequest(
          repo,
          request,
          discard: discard,
          confirmUncovered: confirmUncovered,
        ),
    busyLabel: 'Checking out ${request.branch}…',
  );

  /// `git merge <ref>` into the current branch.
  Future<ActionResult> merge(
    RepoLocation repo,
    String ref,
    MergeStrategy strategy,
  ) => _runLocal(
    repo,
    key: 'merge:$ref',
    scopes: _fullScopes,
    () => _ref.read(gitActionsServiceProvider).merge(repo, ref, strategy),
  );

  /// `git rebase <upstream>`.
  Future<ActionResult> rebase(
    RepoLocation repo,
    String upstream,
    HistoryState expected,
  ) => _runRewrite(
    repo,
    key: 'rebase:$upstream',
    () => _ref.read(gitActionsServiceProvider).rebase(repo, upstream, expected),
  );

  /// `git cherry-pick <sha>` onto the current branch.
  Future<ActionResult> cherryPick(
    RepoLocation repo,
    CommitSha sha,
  ) => _runLocal(
    repo,
    key: 'cherry-pick:${sha.value}',
    scopes: _fullScopes,
    () => _ref.read(gitActionsServiceProvider).cherryPick(repo, sha),
  );

  /// `git revert <sha>`.
  Future<ActionResult> revert(
    RepoLocation repo,
    CommitSha sha,
  ) => _runLocal(
    repo,
    key: 'revert:${sha.value}',
    scopes: _fullScopes,
    () => _ref.read(gitActionsServiceProvider).revert(repo, sha),
  );

  /// `git reset --<mode>` to [to].
  Future<ActionResult> reset(
    RepoLocation repo,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  ) => _runRewrite(
    repo,
    key: 'reset:${to.value}',
    () => _ref.read(gitActionsServiceProvider).reset(repo, to, mode, expected),
  );

  /// `git rebase -i` driven by a scripted [plan].
  Future<ActionResult> interactiveRebase(
    RepoLocation repo,
    RebaseStart start,
    List<RebaseTodoEntry> plan,
  ) => _runRewrite(
    repo,
    key: 'rebase-i:${start.onto.value}',
    () => _ref
        .read(gitActionsServiceProvider)
        .interactiveRebase(repo, start, plan),
    typed: typedMessages(plan),
  );

  /// Rewrites [sha]'s commit message via a scripted rebase.
  Future<ActionResult> rewordCommit(
    RepoLocation repo,
    CommitSha sha,
    String message,
    HistoryState expected,
  ) => _runRewrite(
    repo,
    key: 'reword:${sha.value}',
    () => _ref
        .read(gitActionsServiceProvider)
        .rewordCommit(repo, sha, message, expected),
    typed: [UnappliedMessage(sha, message)],
  );

  /// Folds the staged changes into the commit [target].
  Future<ActionResult> addToCommit(
    RepoLocation repo,
    CommitSha target, {
    required bool sign,
  }) => _runRewrite(
    repo,
    key: 'add:${target.value}',
    () => _ref
        .read(gitActionsServiceProvider)
        .addToCommit(repo, target, sign: sign),
  );

  /// Starts a rebase paused at [sha] for amending.
  Future<ActionResult> editAtCommit(
    RepoLocation repo,
    CommitSha sha,
    HistoryState expected,
  ) => _runRewrite(
    repo,
    key: 'edit:${sha.value}',
    () =>
        _ref.read(gitActionsServiceProvider).editAtCommit(repo, sha, expected),
  );

  /// Switches branches or detaches at an explicit tag or commit, after
  /// discarding the files in [discard].
  Future<ActionResult> checkout(
    RepoLocation repo,
    String ref, {
    bool detach = false,
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _runLocal(
    repo,
    key: 'checkout:$ref',
    scopes: _fullScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .checkout(
          repo,
          ref,
          detach: detach,
          discard: discard,
          confirmUncovered: confirmUncovered,
        ),
    busyLabel: 'Checking out $ref…',
  );

  /// `git checkout --track <remoteRef>` (remote branch → local branch), after
  /// discarding the files in [discard].
  Future<ActionResult> checkoutTrack(
    RepoLocation repo,
    String remoteRef, {
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _runLocal(
    repo,
    key: 'checkout:$remoteRef',
    scopes: _fullScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .checkoutTrack(
          repo,
          remoteRef,
          discard: discard,
          confirmUncovered: confirmUncovered,
        ),
    busyLabel: 'Checking out $remoteRef…',
  );

  /// Undoes what restore point [id] was taken for. The message goes to the
  /// shared feedback surface unless [shownByCaller] says it is on screen.
  Future<ActionResult> restorePoint(
    RepoLocation repo,
    String id, {
    bool Function()? shownByCaller,
  }) async {
    return _runLocal(
      repo,
      key: restorePointActionKey,
      scopes: _fullScopes,
      () => _ref.read(gitActionsServiceProvider).restorePoint(repo, id),
      busyLabel: 'Restoring…',
      shownByCaller: shownByCaller,
    );
  }

  /// Copies what restore point [id] saved to the new [folder] and to new
  /// branches and stashes, with the messages of [restorePoint].
  Future<ActionResult> recoverPoint(
    RepoLocation repo,
    String id,
    String folder,
  ) => _runLocal(
    repo,
    key: restorePointActionKey,
    scopes: _refScopes,
    () => _ref.read(gitActionsServiceProvider).recoverPoint(repo, id, folder),
    busyLabel: 'Copying…',
  );

  /// Puts the lost [work] back next to what is there: a stash on top of the
  /// list, anything else on a new branch.
  Future<ActionResult> bringBack(RepoLocation repo, LostWork work) => _runLocal(
    repo,
    key: 'bring-back-lost:${work.sha!.value}',
    scopes: work.kind == LostKind.stash ? _stashScopes : _refScopes,
    () async {
      final lost = _ref.read(lostWorkOperationsProvider);
      if (work.kind == LostKind.stash) {
        final stored = await _ref
            .read(restorePointsProvider)
            .offerUndo(
              repo,
              'Bring back stash "${work.title}"',
              const RestoreWriteSet.stashDrop(),
              () => lost.storeStash(repo, work),
            );
        return switch (stored) {
          GitSuccess() => const ActionResult(
            ActionOutcome.success,
            message: 'Brought back at the top of the stashes',
            severity: MessageSeverity.success,
          ),
          GitFailure(:final message) => ActionResult(
            ActionOutcome.failed,
            message: 'Could not bring back the stash: $message',
            severity: MessageSeverity.error,
          ),
        };
      }
      final name = freeBranchName(
        work.kind == LostKind.branch
            ? work.branch!
            : 'recovered-${work.sha!.short()}',
        await lost.branchNames(repo),
      );
      final made = await _ref
          .read(gitActionsServiceProvider)
          .createBranch(
            repo,
            name,
            at: work.sha,
            configure: work.kind == LostKind.branch
                ? () => lost.restoreSettings(repo, work, name)
                : null,
          );
      return made.outcome == ActionOutcome.success
          ? ActionResult(
              ActionOutcome.success,
              message: 'Brought back as the branch "$name"',
              severity: MessageSeverity.success,
            )
          : made;
    },
  );

  /// Pushes the commit [sha] back as the removed server branch [remoteRef].
  Future<ActionResult> restoreRemoteBranch(
    BuildContext context,
    RepoLocation repo,
    String remoteRef,
    String sha,
  ) => _run(
    context,
    repo,
    key: 'push:$remoteRef',
    scopes: _refScopes,
    (prompt, progress) => _ref
        .read(gitActionsServiceProvider)
        .restoreRemoteBranch(
          repo,
          remoteRef,
          sha: sha,
          prompt: prompt,
          progress: progress,
        ),
  );

  /// `git branch <name>` (optionally at [at], optionally checked out), on top
  /// of [parent].
  Future<ActionResult> createBranch(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    bool checkout = false,
    String? parent,
    bool Function()? shownByCaller,
  }) => _runLocal(
    repo,
    shownByCaller: shownByCaller,
    key: 'branch-create:$name',
    scopes: checkout ? _fullScopes : _refScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .createBranch(repo, name, at: at, checkout: checkout, parent: parent),
  );

  /// Puts [branch] on [parent] in the stack, or on nothing with null.
  Future<ActionResult> setParent(
    RepoLocation repo,
    String branch,
    String? parent,
  ) => _runLocal(
    repo,
    key: 'branch-parent:$branch',
    scopes: _refScopes,
    () => _ref.read(gitActionsServiceProvider).setParent(repo, branch, parent),
  );

  /// Moves the branches of [plan] onto the new tips of their parents.
  Future<ActionResult> updateStack(RepoLocation repo, StackPlan plan) async =>
      _keepMoved(
        repo,
        await _runLocal(
          repo,
          key: 'stack-update',
          title: 'Update the stack on ${plan.trunk}',
          scopes: _fullScopes,
          () => _ref.read(gitActionsServiceProvider).updateStack(repo, plan),
          busyLabel: 'Updating the stack…',
        ),
      );

  /// The branches an update moved are offered for a push.
  ActionResult _keepMoved(RepoLocation repo, ActionResult result) {
    if (result.moved.isNotEmpty) {
      _ref
          .read(movedBranchesProvider(repo.id).notifier)
          .update((before) => {...before, ...result.moved});
    }
    return result;
  }

  /// `git branch -m <old> <new>`.
  Future<ActionResult> renameBranch(
    RepoLocation repo,
    String oldName,
    String newName, {
    bool Function()? shownByCaller,
  }) => _runLocal(
    repo,
    shownByCaller: shownByCaller,
    key: 'branch-rename:$oldName',
    scopes: _refScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .renameBranch(repo, oldName, newName),
  );

  /// One pending lifecycle and one sidebar/graph reload for a whole batch.
  /// Server-side deletes keep the push auth path (saved account, prompt on an
  /// auth failure); their progress records finish once the views reloaded.
  Future<ActionRun<List<BranchDeleteResult>>> deleteBranches(
    BuildContext context,
    RepoLocation repo,
    List<BranchDeleteRequest> requests, {
    void Function(int done, int total)? onProgress,
  }) async {
    final prompt = DialogAuthPrompt(context, _ref);
    final pushed = <String>[];
    var gone = 0;
    final run = await _ref
        .read(actionRunnerProvider)
        .runAndRefresh(
          key: 'branch-delete-batch',
          repo: repo,
          scopes: _refScopes,
          label: 'Deleting branches…',
          action: () async {
            final results = await _ref
                .read(branchDeletionFlowProvider)
                .deleteMany(
                  repo,
                  requests,
                  onProgress: onProgress,
                  confirmUncovered: (files) =>
                      confirmUncoveredFiles(context, files),
                  deleteRemote: (remoteRef, sha) async {
                    final result = await _ref
                        .read(gitActionsServiceProvider)
                        .deleteRemoteBranch(
                          repo,
                          remoteRef,
                          sha: sha,
                          prompt: prompt,
                          progress: OperationsProgressSink(_ref),
                        );
                    if (result.operationId case final id?) pushed.add(id);
                    return result.outcome == ActionOutcome.failed
                        ? 'Could not delete the branch on the server.'
                        : null;
                  },
                );
            gone = results
                .where((r) => r.error == null || r.worktreeLeft)
                .length;
            if (gone > 0 && gone < results.length) {
              ActionRecord.current?.action =
                  'Delete $gone of ${results.length} branches';
            }
            return results;
          },
        );
    // Without a word it would be quiet, as what an open dialog tells.
    if (run.operationId case final id?
        when gone > 0 && run.value!.any((r) => r.error != null)) {
      _ref.read(operationsProvider.notifier).tell(id);
    }
    pushed.forEach(_ref.read(operationsProvider.notifier).finishSuccess);
    return run;
  }

  /// Removes a worktree, and its branch when [request] names it.
  Future<ActionRun<BranchDeleteResult>> removeWorktreeWithBranch(
    BuildContext context,
    RepoLocation repo,
    BranchDeleteRequest request,
  ) => _ref
      .read(actionRunnerProvider)
      .runAndRefresh(
        key: 'worktree-remove:${request.worktree!.path}',
        repo: repo,
        scopes: _refScopes,
        label: 'Removing worktree…',
        action: () async =>
            (await _ref.read(branchDeletionFlowProvider).deleteMany(
              repo,
              [request],
              confirmUncovered: (files) =>
                  confirmUncoveredFiles(context, files),
            )).single,
      );

  /// `git branch --set-upstream-to=<upstream> <branch>`.
  Future<ActionResult> setUpstream(
    RepoLocation repo,
    String branch,
    String upstream,
  ) => _runLocal(
    repo,
    key: 'upstream:$branch',
    scopes: _refScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .setUpstream(repo, branch, upstream),
  );

  /// `git tag <name>` (optionally at [at]).
  Future<ActionResult> createTag(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    String? message,
    bool Function()? shownByCaller,
  }) => _runLocal(
    repo,
    shownByCaller: shownByCaller,
    key: 'tag-create:$name',
    scopes: _tagScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .createTag(repo, name, at: at, message: message),
  );

  /// `git tag -d <name>`.
  Future<ActionResult> deleteTag(
    RepoLocation repo,
    String name,
  ) => _runLocal(
    repo,
    key: 'tag-delete:$name',
    scopes: _tagScopes,
    () => _ref.read(gitActionsServiceProvider).deleteTag(repo, name),
  );

  /// `git stash push`.
  Future<ActionResult> stashSave(
    RepoLocation repo,
    String message, {
    bool includeUntracked = false,
    List<String> paths = const [],
  }) => _runLocal(
    repo,
    key: 'stash-save',
    scopes: _stashScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .stashSave(
          repo,
          message,
          includeUntracked: includeUntracked,
          paths: paths,
        ),
  );

  /// `git stash apply stash@{index}`.
  Future<ActionResult> stashApply(
    BuildContext context,
    RepoLocation repo,
    Stash stash,
  ) => _applyStash(context, repo, stash, pop: false);

  /// `git stash pop stash@{index}`.
  Future<ActionResult> stashPop(
    BuildContext context,
    RepoLocation repo,
    Stash stash,
  ) => _applyStash(context, repo, stash, pop: true);

  Future<ActionResult> _applyStash(
    BuildContext context,
    RepoLocation repo,
    Stash stash, {
    required bool pop,
  }) async {
    final safety = _ref.read(stashSafetyOperationsProvider);
    final checked = await safety.overlap(repo, stash);
    if (!context.mounted) return const ActionResult(ActionOutcome.failed);
    if (checked case GitFailure<List<String>>(:final message)) {
      final result = ActionResult(
        ActionOutcome.failed,
        message: message.trim().isEmpty
            ? 'Git could not check the stash for overlapping edits.'
            : 'Stash check failed: $message',
        severity: MessageSeverity.error,
      );
      _ref.read(actionFeedbackProvider).showActionFailure(result.message!);
      return result;
    }
    final paths = (checked as GitSuccess<List<String>>).value;
    if (paths.isEmpty) {
      return _runLocal(
        repo,
        key: 'stash-restore:${stash.index}',
        scopes: _stashScopes,
        applyingStash: true,
        () => pop
            ? _ref.read(gitActionsServiceProvider).stashPop(repo, stash)
            : _ref.read(gitActionsServiceProvider).stashApply(repo, stash),
      );
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: 'Stash overlaps local changes',
        width: 560,
        subtitle:
            'These files have changes in both the stash and your worktree.',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final path in paths) Text(path)],
        ),
        actions: [
          AppButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          AppButton.primary(
            label: pop
                ? 'Stash my changes and pop'
                : 'Stash my changes and apply',
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return const ActionResult(ActionOutcome.failed);
    }
    return _runLocal(
      repo,
      key: 'stash-restore:${stash.index}',
      scopes: _stashScopes,
      applyingStash: true,
      () async {
        final result = await _ref
            .read(restorePointsProvider)
            .protect(
              repo,
              '${pop ? 'Pop' : 'Apply'} stash "${stash.message}"',
              RestoreWriteSet.stashApply(stash.sha, overLocal: true),
              () => safety.applyPreservingLocal(repo, stash, pop: pop),
              confirmUncovered: (files) =>
                  confirmUncoveredFiles(context, files),
            );
        return switch (result) {
          GitSuccess<StashRestoreResult>(:final value) when value.hasConflict =>
            ActionResult(
              ActionOutcome.conflict,
              message:
                  'Resolve conflicts in Changes for '
                  '${value.conflicts.join(', ')}. '
                  'Your local edits remain in '
                  '${value.localStash}. '
                  'The target stash was kept.',
              severity: MessageSeverity.error,
            ),
          GitSuccess<StashRestoreResult>() => const ActionResult(
            ActionOutcome.success,
          ),
          GitFailure<StashRestoreResult>(:final message) => ActionResult(
            ActionOutcome.failed,
            message: message.trim().isEmpty
                ? GitActionsService.stashRestoreFailure
                : 'Stash apply failed: $message',
            severity: MessageSeverity.error,
          ),
        };
      },
    );
  }

  /// `git stash drop stash@{index}`.
  Future<ActionResult> stashDrop(
    RepoLocation repo,
    Stash stash,
  ) => _runLocal(
    repo,
    key: 'stash-drop:${stash.index}',
    scopes: _stashScopes,
    () => _ref.read(gitActionsServiceProvider).stashDrop(repo, stash),
  );

  /// Resolves a conflicted file by taking one side wholesale.
  Future<ActionResult> takeConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
    required bool edited,
    required bool submodule,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _runLocal(
    repo,
    key: 'conflict:$path',
    title: 'Resolve $path',
    scopes: _worktreeScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .takeConflictSide(
          repo,
          path,
          ours: ours,
          edited: edited,
          submodule: submodule,
          confirmUncovered: confirmUncovered,
        ),
  );

  /// Resolves a conflicted file by keeping it although a side deleted it.
  Future<ActionResult> keepConflictedFile(RepoLocation repo, String path) =>
      _runLocal(
        repo,
        key: 'conflict:$path',
        title: 'Resolve $path',
        scopes: _worktreeScopes,
        () =>
            _ref.read(gitActionsServiceProvider).keepConflictedFile(repo, path),
      );

  /// Resolves a conflicted file with what it holds on disk.
  Future<ActionResult> markResolved(RepoLocation repo, String path) =>
      _runLocal(
        repo,
        key: 'conflict:$path',
        title: 'Resolve $path',
        scopes: _worktreeScopes,
        () => _ref.read(gitActionsServiceProvider).markResolved(repo, path),
      );

  /// Makes the file at [path] what it was in [version].
  Future<ActionResult> bringFileBack(
    BuildContext context,
    RepoLocation repo,
    String path, {
    required String version,
    required String blob,
    required bool executable,
  }) => _runLocal(
    repo,
    key: 'bring-back:$path',
    scopes: _worktreeScopes,
    () => _ref
        .read(gitActionsServiceProvider)
        .bringFileBack(
          repo,
          path,
          version: version,
          blob: blob,
          executable: executable,
          confirmUncovered: (files) => confirmUncoveredFiles(context, files),
        ),
  );

  /// Runs [step] of the merge, rebase, cherry-pick or revert in progress.
  Future<ActionResult> operationStep(
    RepoLocation repo,
    StoppedOperation stopped,
    OperationStep step, {
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async => _keepMoved(
    repo,
    await _runLocal(
      repo,
      key: 'operation-step',
      title: switch (step) {
        OperationStep.resume ||
        OperationStep.commitEmpty => 'Continue ${stopped.label.toLowerCase()}',
        OperationStep.skip => 'Skip ${stopped.commitLabel}',
        OperationStep.abort => 'Abort ${stopped.label.toLowerCase()}',
      },
      scopes: _fullScopes,
      () => _ref
          .read(gitActionsServiceProvider)
          .operationStep(
            repo,
            stopped,
            step,
            confirmUncovered: confirmUncovered,
          ),
    ),
  );

  /// Streamed network action: the progress record it starts stays running
  /// until the runner's refresh lands, so the toast never claims success
  /// before the graph and sidebar show the new commits.
  Future<ActionResult> _run(
    BuildContext context,
    RepoLocation repo,
    Future<ActionResult> Function(AuthPrompt prompt, ProgressSink progress)
    op, {
    required String key,
    required Set<RefreshScope> scopes,
    String? busyLabel,
  }) async {
    return _finish(
      repo,
      again: () => _run(
        context,
        repo,
        op,
        key: key,
        scopes: scopes,
        busyLabel: busyLabel,
      ),
      await _ref
          .read(actionRunnerProvider)
          .runAndRefresh<ActionResult>(
            key: key,
            repo: repo,
            scopes: scopes,
            label: busyLabel,
            action: () => op(
              DialogAuthPrompt(context, _ref),
              OperationsProgressSink(_ref),
            ),
            failed: (result) => result.outcome == ActionOutcome.failed,
            operationId: (result) => result.operationId,
          ),
    );
  }

  /// Local (non-streamed) action: no progress toast while it runs — the
  /// blocking indicator is the feedback, and it stays up until the declared
  /// views have reloaded.
  Future<ActionResult> _runLocal(
    RepoLocation repo,
    Future<ActionResult> Function() op, {
    required String key,
    required Set<RefreshScope> scopes,
    String? busyLabel,
    String? title,
    bool applyingStash = false,
    bool Function()? shownByCaller,
  }) async {
    return _finish(
      repo,
      shownByCaller: shownByCaller,
      applyingStash: applyingStash,
      again: () => _runLocal(
        repo,
        op,
        key: key,
        scopes: scopes,
        busyLabel: busyLabel,
        title: title,
        applyingStash: applyingStash,
      ),
      await _ref
          .read(actionRunnerProvider)
          .runAndRefresh<ActionResult>(
            key: key,
            repo: repo,
            scopes: scopes,
            label: busyLabel,
            title: title,
            action: op,
            failed: (result) => result.outcome == ActionOutcome.failed,
          ),
    );
  }

  /// Local action that rewrites the history the user saw in [repo]. Another
  /// repository opened meanwhile stops it, and the messages in [typed] are
  /// shown again when nothing runs.
  Future<ActionResult> _runRewrite(
    RepoLocation repo,
    Future<ActionResult> Function() op, {
    required String key,
    List<UnappliedMessage> typed = const [],
  }) async {
    if (_ref.read(activeWorkspaceIdProvider) != repo.id) {
      _ref
          .read(actionFeedbackProvider)
          .showActionFailure(historyChangedMessage, repo: repo);
      _showUnapplied(repo, typed);
      return const ActionResult(ActionOutcome.failed);
    }
    var ran = false;
    final result = await _runLocal(
      repo,
      () {
        ran = true;
        return op();
      },
      key: key,
      scopes: _fullScopes,
    );
    if (!ran) _showUnapplied(repo, typed);
    return result;
  }

  void _showUnapplied(RepoLocation repo, List<UnappliedMessage> messages) {
    if (messages.isEmpty) return;
    _ref
        .read(actionFeedbackProvider)
        .showActionFailure(
          [
            for (final UnappliedMessage(:commit, :text) in messages)
              '${commit.short()}:\n$text',
          ].join('\n\n'),
          label: 'Commit messages not applied',
          repo: repo,
        );
  }

  /// Surfaces the action's own message (git's words) on the shared feedback
  /// surface. A refresh failure is reported by the runner instead, so it can
  /// never read as a failed command. When a lock the app itself left is in the
  /// way, Retry removes it and runs the action [again]. Any other message is
  /// left to the caller when [shownByCaller] says it shows it, and so are the
  /// changes in the way of a switch: the caller asks what to do with them. Of
  /// what ended while another repository is on screen, only a conflict and a
  /// failure are told.
  ActionResult _finish(
    RepoLocation repo,
    ActionRun<ActionResult> run, {
    required Future<ActionResult> Function() again,
    bool applyingStash = false,
    bool Function()? shownByCaller,
  }) {
    final result = run.value;
    if (result == null) return const ActionResult(ActionOutcome.failed);
    final isStale = run.status == ActionRunStatus.stale;
    final message = switch (result) {
      // These two show it by themselves.
      ActionResult(outcome: ActionOutcome.conflict, message: final text?)
          when !isStale && !applyingStash &&
              !const {
                MainView.changes,
                MainView.graph,
              }.contains(_ref.read(mainViewProvider)) =>
        '$text Changes shows the conflict.',
      _ => result.message,
    };
    if (message != null &&
        (!isStale || result.severity == MessageSeverity.error)) {
      final feedback = _ref.read(actionFeedbackProvider);
      final shown = result.inTheWay != null || (shownByCaller?.call() ?? false);
      if (result.severity == MessageSeverity.error) {
        final service = _ref.read(gitActionsServiceProvider);
        final lock = message.contains('index.lock')
            ? service.leftLock(message)
            : null;
        if (lock == null && !shown) {
          final solve = applyingStash &&
              !isStale &&
              (result.outcome == ActionOutcome.conflict ||
                  (_ref.read(repoStatusProvider(repo)).value?.hasConflicts ??
                      false));
          if (solve) {
            _ref.read(branchDrawerRequestProvider.notifier).state = false;
          }
          feedback.showActionFailure(
            message,
            repo: repo,
            retryLabel: solve ? 'Solve conflicts' : 'Retry',
            retry: !solve
                ? null
                : () {
                    if (_ref.read(activeWorkspaceIdProvider) != repo.id) return;
                    _ref.read(branchDrawerRequestProvider.notifier).state =
                        false;
                    _ref.read(settingsOpenProvider.notifier).state = false;
                    _ref.read(mainViewProvider.notifier).state =
                        MainView.changes;
                  },
          );
        } else if (lock != null) {
          feedback.showActionFailure(
            '$message\nA command GitOpen stopped left it. Retry removes the '
            'lock file and runs the action again.',
            repo: repo,
            retry: () async {
              final removed = await service.removeLeftLock(lock);
              if (removed.message case final error?) {
                feedback.showActionFailure(error, repo: repo);
              } else {
                await again();
              }
            },
          );
        }
      } else if (!shown) {
        feedback.showActionSuccess(message, operation: run.operationId);
      }
    }
    _showUnapplied(repo, result.unapplied);
    return result.withOperation(run.operationId);
  }
}

/// Everything a worktree-changing action touches.
const Set<RefreshScope> _fullScopes = {
  RefreshScope.status,
  RefreshScope.branches,
  RefreshScope.sidebar,
  RefreshScope.graph,
  RefreshScope.repoState,
  RefreshScope.workingCopy,
};

/// Ref bookkeeping: branches move, the worktree does not.
const Set<RefreshScope> _refScopes = {
  RefreshScope.status,
  RefreshScope.branches,
  RefreshScope.sidebar,
  RefreshScope.graph,
  RefreshScope.repoState,
};

/// Tags decorate the graph and list in the sidebar; no branch list changes.
const Set<RefreshScope> _tagScopes = {
  RefreshScope.status,
  RefreshScope.sidebar,
  RefreshScope.graph,
  RefreshScope.repoState,
};

/// Stashes change the worktree and the sidebar's stash list, not the graph.
const Set<RefreshScope> _stashScopes = {
  RefreshScope.status,
  RefreshScope.sidebar,
  RefreshScope.repoState,
  RefreshScope.workingCopy,
};

/// Worktree-only edits (conflict sides).
const Set<RefreshScope> _worktreeScopes = {
  RefreshScope.status,
  RefreshScope.repoState,
  RefreshScope.workingCopy,
};
