import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/push_branch_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/git/stack_push.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/operations/sync_operations.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/toolbar/branch_picker_dialog.dart';
import 'package:gitopen/ui/toolbar/repo_action.dart';
import 'package:gitopen/ui/toolbar/toolbar_buttons.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// Fetch, and the ways to pull. The way chosen is the one Pull uses from then
/// on, as in the settings.
List<RepoActionEntry> pullActions(
  RepoLocation repo, {
  required DefaultPullStrategy strategy,
}) => [
  AppMenuItem(
    icon: Icons.cloud_download_outlined,
    label: 'Fetch',
    value: (context, ref) async => SyncActions(context, ref).fetch(repo),
  ),
  const AppMenuDivider(),
  for (final (way, label) in const [
    (DefaultPullStrategy.merge, 'Pull with a merge'),
    (DefaultPullStrategy.rebase, 'Pull with a rebase'),
    (DefaultPullStrategy.ffOnly, 'Pull only as a fast-forward'),
  ])
    AppMenuItem(
      icon: Icons.south,
      label: label,
      selected: way == strategy,
      value: (context, ref) => SyncActions(context, ref).pull(repo, way: way),
    ),
];

/// The special ways to push.
List<RepoActionEntry> pushActions(RepoLocation repo) => [
  for (final (id, icon, label) in const [
    ('tags', Icons.local_offer_outlined, 'Push tags'),
    ('branch', Icons.alt_route, 'Push branch…'),
  ])
    AppMenuItem(
      icon: icon,
      label: label,
      value: (context, ref) =>
          SyncActions(context, ref)._runFromPushMenu(repo, id),
    ),
  const AppMenuDivider(),
  AppMenuItem(
    icon: Icons.warning_amber_outlined,
    label: 'Force push (--force-with-lease)',
    danger: true,
    value: (context, ref) =>
        SyncActions(context, ref)._runFromPushMenu(repo, 'force'),
  ),
];

/// Pull and Push of the bar, each with its count and the caret of its menu.
class GitToolbar extends ConsumerWidget {
  const GitToolbar({required this.repo, super.key});

  bool _hasLocalAction(WidgetRef ref, RepoLocation repo) {
    if (ref.watch(settingsOpenProvider)) return true;
    return switch (ref.watch(mainViewProvider)) {
      MainView.changes =>
        ref.watch(hasTakenProvider(repo)) ||
            ref.watch(openAdditionProvider(repo.id)) != null ||
            ref.watch(
              commitDraftsProvider.select(
                (drafts) => drafts[repo.id.value]?.amend ?? false,
              ),
            ),
      MainView.graph =>
        ref.watch(openStackProvider(repo.id)) != null ||
            ref.watch(openPreviewProvider(repo.id)) != null ||
            (ref
                    .watch(stackPushProvider(repo))
                    .value
                    ?.any(
                      (push) => push.unknown == null,
                    ) ??
                false),
      _ => false,
    };
  }

  /// Null while no repository is open: both are off then.
  final RepoLocation? repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = this.repo;
    final status = repo == null
        ? null
        : ref.watch(repoStatusProvider(repo)).value;
    final ahead = status?.ahead ?? 0;
    final behind = status?.behind ?? 0;
    final sync = ref.watch(syncOperationsProvider).buttons;
    final keys = ref.watch(appSettingsProvider.select((s) => s.keybindings));
    final way = ref.watch(
      appSettingsProvider.select((settings) => settings.defaultPullStrategy),
    );
    final how = switch (way) {
      DefaultPullStrategy.merge when _fastForwards(status) =>
        'as a fast-forward',
      DefaultPullStrategy.merge => 'with a merge',
      DefaultPullStrategy.rebase => 'with a rebase',
      DefaultPullStrategy.ffOnly => 'only as a fast-forward',
    };
    // Git does one of the two at a time.
    final off =
        repo == null ||
        sync.values.any(
          (shown) =>
              shown.settling ||
              shown.operation.status == OperationStatus.running,
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SyncProgress(
          key: ValueKey((repo?.id, SyncButton.pull)),
          shown: sync[SyncButton.pull],
          child: ToolbarSplitButton(
            icon: LineIcons.pull,
            label: 'Pull',
            count: behind,
            semanticLabel: behind == 0
                ? 'Pull'
                : 'Pull, ${commitsInWords(behind)} to pull',
            tooltip: withShortcut(
              status?.upstream == null
                  ? 'Choose a branch to pull $how'
                  : 'Pull ${status!.upstream} $how',
              keys['pull'],
            ),
            onTap: off
                ? null
                : () => unawaited(SyncActions(context, ref).pull(repo)),
            menuTooltip:
                '${withShortcut('Fetch', keys['fetch'])} and ways to pull',
            onMenu: (context) => unawaited(
              showActionMenu(
                context,
                ref,
                pullActions(
                  repo!,
                  strategy: way,
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: AppSpacing.of(context).sm),
        _SyncProgress(
          key: ValueKey((repo?.id, SyncButton.push)),
          shown: sync[SyncButton.push],
          child: ToolbarSplitButton(
            icon: LineIcons.push,
            label: 'Push',
            count: ahead,
            filled:
                ahead > 0 &&
                repo != null &&
                !status!.hasConflicts &&
                !_hasLocalAction(ref, repo),
            semanticLabel: ahead == 0
                ? 'Push'
                : 'Push, ${commitsInWords(ahead)} to push',
            tooltip: withShortcut('Push to origin', keys['push']),
            onTap: off
                ? null
                : () => unawaited(SyncActions(context, ref).push(repo)),
            menuTooltip: 'More push options',
            onMenu: (context) =>
                unawaited(showActionMenu(context, ref, pushActions(repo!))),
          ),
        ),
      ],
    );
  }
}

/// Pull or Push, with the operation it shows, if any.
class _SyncProgress extends ConsumerWidget {
  const _SyncProgress({required this.shown, required this.child, super.key});

  final SyncOperation? shown;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = this.shown;
    if (shown == null) {
      return ProgressButton(work: null, succeeded: false, child: child);
    }
    final (:operation, action: _, :settling) = shown;
    final status = operation.status;
    final (doing, title) = switch (operation.kind) {
      OpKind.fetch => ('Fetching', 'Fetch failed'),
      OpKind.pull => ('Pulling', 'Pull failed'),
      _ => ('Pushing', 'Push failed'),
    };
    void dismiss() =>
        ref.read(syncOperationsProvider.notifier).dismiss(operation);
    final refresh = operation.onRetry != null;
    final authenticate = !refresh &&
        const {
          'Authentication required',
          'Repository not visible to current account',
          remoteAccessDenied,
        }.contains(operation.errorMessage);
    return ProgressButton(
      succeeded: status == OperationStatus.success,
      work: switch (status) {
        OperationStatus.running => ButtonWork(
          name: doing,
          phase: operation.phase,
          fraction: operation.progress,
          onCancel: operation.onCancel == null
              ? null
              : () =>
                    ref.read(operationsProvider.notifier).cancel(operation.id),
        ),
        OperationStatus.cancelled when settling => const ButtonWork(
          name: 'Stopping',
        ),
        OperationStatus.failed when settling => ButtonWork(name: doing),
        _ => null,
      },
      failure: status == OperationStatus.failed && !settling
          ? ButtonFailure(
              // Git did its part when what can be tried again is not git.
              title: refresh ? 'Views not updated' : title,
              repository: operation.repo!.displayName,
              actionLabel: refresh
                  ? 'Refresh'
                  : authenticate
                  ? 'Authentication'
                  : 'Retry',
              actionIcon: authenticate ? Icons.person_outline : Icons.refresh,
              expires: operation.finishedAt!.add(noticeDuration),
              reason: operation.errorMessage ?? 'Git did not say why.',
              onDismiss: dismiss,
              onAction: () {
                dismiss();
                if (authenticate) {
                  openSettingsSection(ref, SettingsSectionId.authentication);
                } else {
                  SyncActions(context, ref)._again(shown);
                }
              },
            )
          : null,
      child: child,
    );
  }
}

String commitsInWords(int count) => count == 1 ? '1 commit' : '$count commits';

/// Whether a merge has nothing of the current branch to merge.
bool _fastForwards(RepoStatus? status) =>
    status != null &&
    status.upstream != null &&
    !status.isUpstreamGone &&
    status.ahead == 0;

class SyncActions {
  const SyncActions(this.context, this.ref);
  final BuildContext context;
  final WidgetRef ref;

  void fetch(RepoLocation repo) =>
      unawaited(ref.read(gitActionsControllerProvider).fetch(context, repo));

  /// Pulls the usual way, or the given [way], which is the usual one from then
  /// on.
  Future<void> pull(
    RepoLocation repo, {
    DefaultPullStrategy? way,
    PullSource? from,
  }) async {
    await ref.read(gitActionsControllerProvider).pull(
      context,
      repo,
      from: from,
      confirm: () => _confirmPull(repo, way, from),
    );
  }

  Future<({PullSource? from})?> _confirmPull(
    RepoLocation repo,
    DefaultPullStrategy? way,
    PullSource? initial,
  ) async {
    var from = initial;
    final RepoStatus status;
    try {
      status = await ref.read(repoStatusProvider(repo).future);
    } on Object catch (error) {
      if (context.mounted) {
        ref.read(actionFeedbackProvider).showActionFailure(
          errorSentence(error),
          repo: repo,
        );
      }
      return null;
    }
    if (!context.mounted || !isOnScreen(context, repo)) return null;
    final branch = from?.branch ?? status.currentBranch;
    if (branch == null) {
      ref.read(actionFeedbackProvider).showActionFailure(
        'Switch to a branch before pulling.',
        repo: repo,
      );
      return null;
    }
    if (from == null && status.upstream == null) {
      final List<Remote> remotes;
      try {
        remotes = await ref.read(gitReadOperationsProvider).getRemotes(repo);
      } on Object catch (error) {
        if (context.mounted) {
          ref.read(actionFeedbackProvider).showActionFailure(
            errorSentence(error),
            repo: repo,
          );
        }
        return null;
      }
      if (!context.mounted || !isOnScreen(context, repo)) return null;
      final selected = await showDialog<String>(
        context: context,
        builder: (_) => BranchPickerDialog.remote(
          title: 'Choose a branch to pull into $branch',
          branch: branch,
          remotes: remotes,
          confirmLabel: 'Choose branch',
        ),
      );
      if (selected == null || !context.mounted || !isOnScreen(context, repo)) {
        return null;
      }
      final remote = remoteNameForBranch(selected, remotes.map((r) => r.name));
      if (remote == null) return null;
      from = (
        branch: branch,
        remote: remote,
        ref: 'refs/heads/${selected.substring(remote.length + 1)}',
      );
    }
    final source = from == null
        ? status.upstream!
        : '${from.remote}/${from.ref.replaceFirst('refs/heads/', '')}';
    if (!await _confirm(
      'Pull $source into $branch?',
      switch (way ?? ref.read(appSettingsProvider).defaultPullStrategy) {
        DefaultPullStrategy.merge
            when source == status.upstream && _fastForwards(status) =>
          'This moves the current branch forward to the latest changes from '
              '$source: it has no commits of its own to merge.',
        DefaultPullStrategy.merge =>
          'This merges the latest changes from $source into the current '
              'branch.',
        DefaultPullStrategy.rebase =>
          'This rebases the current branch onto the latest changes from '
              '$source.',
        DefaultPullStrategy.ffOnly =>
          'This moves the current branch to the latest changes from $source, '
              'only if it can fast-forward.',
      },
      'Pull',
    )) {
      return null;
    }
    if (!context.mounted || !isOnScreen(context, repo)) return null;
    if (way != null) {
      await ref.read(appSettingsProvider.notifier).setDefaultPullStrategy(way);
    }
    return (from: from);
  }

  Future<void> push(RepoLocation repo) async {
    await ref
        .read(gitActionsControllerProvider)
        .push(
          context,
          repo,
          onPull: (from) => pull(repo, from: from),
          confirm: ref.read(appSettingsProvider).confirmPushPull
              ? (target, ahead) async {
                  final (remote, body) = await _whatGoes(repo, target, ahead);
                  return context.mounted &&
                      (ModalRoute.of(context)?.isCurrent ?? true) &&
                      await _confirm('Push to $remote?', body, 'Push');
                }
              : null,
        );
  }

  /// Where a push of the current branch goes, and what it sends there.
  Future<(String remote, String words)> _whatGoes(
    RepoLocation repo,
    ForcePushTarget? target,
    int? ahead,
  ) async {
    final git = ref.read(gitReadOperationsProvider);
    if (target == null) {
      return ('origin', 'This sends the current branch to origin.');
    }
    final ForcePushTarget(:branch, :destination, :remote, :expected) = target;
    // A remote that is not set up has no address but its name.
    final address = target.urls.join() == remote
        ? ''
        : ':\n${target.urls.map(redactSecrets).join('\n')}';
    final where = destination == branch ? remote : '"$destination" on $remote';
    final DateTime? fetched;
    try {
      fetched = await ref.read(lastFetchProvider(repo).future);
    } on Exception {
      return (remote, 'This sends "$branch" to $where$address');
    }
    const most = 100;
    final int? count;
    var cut = false;
    var known = true;
    try {
      final others = expected == null
          ? await git.getRemoteBranches(repo)
          : const <Branch>[];
      cut = others is CutBranches;
      known =
          fetched != null ||
          expected != null ||
          others.any((other) => other.name.startsWith('$remote/'));
      count = expected != null
          ? ahead
          : (await git
                    .getCommits(
                      repo,
                      CommitQuery(
                        refs: [
                          target.sha,
                          for (final other in others)
                            if (other.name.startsWith('$remote/'))
                              if (other.tipSha case final tip?) '^${tip.value}',
                        ],
                        take: most,
                      ),
                    )
                    .toList())
                .length;
    } on GitReadException {
      return (remote, 'This sends "$branch" to $where$address');
    }
    if (count == null) {
      return (remote, 'This sends "$branch" to $where$address');
    }
    // A clone reads the server without leaving the date of a fetch.
    final age = fetched == null ? null : relativeTime(fetched, DateTime.now());
    if (expected == null) {
      if (!known) {
        return (
          remote,
          '$remote has never been fetched here. '
              'This sends "$branch" to $where$address',
        );
      }
      final when = switch (age) {
        null => 'when this repository was cloned',
        'now' => 'at the last fetch',
        _ => 'at the last fetch, $age',
      };
      final commits = count == most
          ? 'more than ${most - 1} commits'
          : commitsInWords(count);
      final doubt = cut
          ? '\n\nReading the server branches took too long, so $remote can '
                'have some of these commits already.'
          : '';
      return (
        remote,
        '$remote did not have "$destination" $when. '
            'This sends "$branch" with $commits$address$doubt',
      );
    }
    final from = switch (age) {
      null => ', not fetched since it was cloned',
      'now' => '',
      _ => ', counted from the last fetch, $age',
    };
    return (
      remote,
      count == 0
          ? '$remote has every commit of "$branch" already$from$address'
          : 'This sends ${commitsInWords(count)} of "$branch" to '
                '$where$from$address',
    );
  }

  /// Asks before the tags go, with the ones the server does not have. Returns
  /// the remote they go to, or null when they do not go.
  Future<String?> _confirmTags(RepoLocation repo) async {
    if (!ref.read(appSettingsProvider).confirmPushPull) {
      switch (await ref.read(gitActionsServiceProvider).pushRemote(repo)) {
        case GitFailure(:final message):
          if (context.mounted) {
            ref
                .read(actionFeedbackProvider)
                .showActionFailure(message, repo: repo);
          }
          return null;
        case GitSuccess(:final value):
          return value;
      }
    }
    final key = '${repo.id.value}/push-tags';
    final busy = ref.read(busyProvider.notifier);
    if (ref.read(busyProvider).isRunning(key)) return null;
    busy.begin(key, 'Reading the tags of the server…');
    final TagsToPush tags;
    try {
      tags = await ref.read(tagsToPushReaderProvider)(repo);
    } on Object catch (error) {
      if (context.mounted) {
        ref
            .read(actionFeedbackProvider)
            .showActionFailure(
              ref.read(gitErrorTextProvider)(error),
              repo: repo,
            );
      }
      return null;
    } finally {
      busy.end(key);
    }
    // Asked twice meanwhile, or about a repository that went away.
    if (!context.mounted ||
        !isOnScreen(context, repo) ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return null;
    }
    final (:remote, :urls, :local, :missing) = tags;
    final sent = missing ?? local;
    final count = sent.length == 1 ? '1 tag' : '${sent.length} tags';
    final confirmed = await _confirm(
      'Push tags to $remote?',
      [
        if (local.isEmpty)
          'This repository has no tags.'
        else if (missing == null)
          '$remote could not be asked which tags it has. This sends the ones '
              'of this repository that are not there:'
        else if (missing.isEmpty)
          '$remote has every tag of this repository already.'
        else
          'This sends $count that $remote does not have:',
        if (sent.isNotEmpty) shortList(sent, separator: '\n'),
        if (urls.isNotEmpty) '\nTo ${urls.map(redactSecrets).join('\n')}',
      ].join('\n'),
      'Push tags',
    );
    return confirmed ? remote : null;
  }

  /// Returns whether the action may proceed: shows a confirmation dialog when
  /// the `confirmPushPull` setting is on, otherwise proceeds immediately.
  Future<bool> _confirm(String title, String body, String confirmLabel) async {
    if (!ref.read(appSettingsProvider).confirmPushPull) return true;
    return ConfirmDialog.show(
      context,
      title: title,
      body: body,
      confirmLabel: confirmLabel,
    );
  }

  /// Runs once more what [failed] was.
  void _again(SyncOperation failed) {
    final (:operation, :action, settling: _) = failed;
    final onRetry = operation.onRetry;
    if (onRetry != null) return onRetry();
    final repo = operation.repo!;
    final actions = ref.read(gitActionsControllerProvider);
    final colon = action.indexOf(':');
    final target = colon < 0 ? '' : action.substring(colon + 1);
    final run = switch (colon < 0 ? action : action.substring(0, colon)) {
      'fetch' when target.isEmpty => actions.fetch(context, repo),
      'fetch' => actions.fetchRemote(context, repo, target),
      'pull' => switch (target.split(':')) {
        [final branch, final remote, final ref] => actions.pull(
          context,
          repo,
          from: (branch: branch, remote: remote, ref: ref),
        ),
        _ => actions.pull(context, repo),
      },
      'push-tag' => actions.pushTag(context, repo, target),
      // What it replaces may have changed since, so it is confirmed again.
      'push' when target == 'force' => _runFromPushMenu(repo, 'force'),
      // A remote and no branch: its tags.
      _ when target.length > 1 && target.endsWith('/') => actions.push(
        context,
        repo,
        remote: target.substring(0, target.length - 1),
        pushTags: true,
      ),
      _ when target.length > 1 => actions.push(
        context,
        repo,
        remote: target.substring(0, target.indexOf('/')),
        branch: target.substring(target.indexOf('/') + 1),
      ),
      _ => actions.push(context, repo),
    };
    unawaited(run);
  }

  Future<void> _runFromPushMenu(RepoLocation repo, String selected) async {
    final actions = ref.read(gitActionsControllerProvider);
    switch (selected) {
      case 'force':
        final resolved = await ref
            .read(gitActionsServiceProvider)
            .resolveForcePush(repo);
        if (!context.mounted) return;
        switch (resolved) {
          case GitFailure(:final message):
            ref.read(actionFeedbackProvider).showActionFailure(
              message,
              repo: repo,
            );
          case GitSuccess(value: final target):
            if (!await confirmForcePush(context, target) || !context.mounted) {
              return;
            }
            await actions.forcePush(context, repo, target);
        }
      case 'tags':
        final remote = await _confirmTags(repo);
        if (remote == null || !context.mounted) return;
        await actions.push(context, repo, remote: remote, pushTags: true);
      case 'branch':
        final picked = await PushBranchDialog.show(context, ref, repo);
        if (picked == null || !context.mounted) return;
        await actions.push(
          context,
          repo,
          remote: picked.remote,
          branch: picked.branch,
          onPull: (from) => pull(repo, from: from),
        );
    }
  }
}
