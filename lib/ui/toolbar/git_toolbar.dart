import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/push_branch_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/toolbar/repo_action.dart';
import 'package:gitopen/ui/toolbar/toolbar_buttons.dart';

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
      value: (context, ref) async {
        await ref
            .read(appSettingsProvider.notifier)
            .setDefaultPullStrategy(way);
        if (!context.mounted) return;
        await SyncActions(context, ref).pull(repo);
      },
    ),
];

/// The special ways to push.
List<RepoActionEntry> pushActions(RepoLocation repo) => [
  for (final (id, icon, label) in const [
    ('force', Icons.warning_amber_outlined, 'Force push (--force-with-lease)'),
    ('tags', Icons.local_offer_outlined, 'Push tags'),
    ('branch', Icons.alt_route, 'Push branch…'),
  ])
    AppMenuItem(
      icon: icon,
      label: label,
      danger: id == 'force',
      value: (context, ref) =>
          SyncActions(context, ref)._runFromPushMenu(repo, id),
    ),
];

/// Pull and Push of the bar, each with its count and the caret of its menu.
class GitToolbar extends ConsumerWidget {
  const GitToolbar({required this.repo, super.key});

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
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ToolbarSplitButton(
          icon: LineIcons.pull,
          label: 'Pull',
          count: behind,
          semanticLabel: behind == 0
              ? 'Pull'
              : 'Pull, ${commitsInWords(behind)} to pull',
          tooltip: 'Pull from origin',
          onTap: repo == null
              ? null
              : () => unawaited(SyncActions(context, ref).pull(repo)),
          menuTooltip: 'Fetch and ways to pull',
          onMenu: (context) => unawaited(
            showActionMenu(
              context,
              ref,
              pullActions(
                repo!,
                strategy: ref.read(appSettingsProvider).defaultPullStrategy,
              ),
            ),
          ),
        ),
        SizedBox(width: AppSpacing.of(context).sm),
        ToolbarSplitButton(
          icon: LineIcons.push,
          label: 'Push',
          count: ahead,
          filled: ahead > 0,
          semanticLabel: ahead == 0
              ? 'Push'
              : 'Push, ${commitsInWords(ahead)} to push',
          tooltip: 'Push to origin',
          onTap: repo == null
              ? null
              : () => unawaited(SyncActions(context, ref).push(repo)),
          menuTooltip: 'More push options',
          onMenu: (context) =>
              unawaited(showActionMenu(context, ref, pushActions(repo!))),
        ),
      ],
    );
  }
}

String commitsInWords(int count) => count == 1 ? '1 commit' : '$count commits';

class SyncActions {
  const SyncActions(this.context, this.ref);
  final BuildContext context;
  final WidgetRef ref;

  void fetch(RepoLocation repo) =>
      unawaited(ref.read(gitActionsControllerProvider).fetch(context, repo));

  Future<void> pull(RepoLocation repo) async {
    if (!await _confirm(
      'Pull from origin?',
      'This merges the latest changes from origin into the current branch.',
      'Pull',
    )) {
      return;
    }
    if (!context.mounted) return;
    await ref.read(gitActionsControllerProvider).pull(context, repo);
  }

  Future<void> push(RepoLocation repo) async {
    if (!await _confirm(
      'Push to origin?',
      'This sends the current branch to origin.',
      'Push',
    )) {
      return;
    }
    if (!context.mounted) return;
    await ref.read(gitActionsControllerProvider).push(context, repo);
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

  Future<void> _runFromPushMenu(RepoLocation repo, String selected) async {
    final actions = ref.read(gitActionsControllerProvider);
    switch (selected) {
      case 'force':
        final confirmed = await ConfirmDialog.show(
          context,
          title: 'Force push?',
          body:
              'This rewrites the remote branch using --force-with-lease, '
              'and refuses if someone else pushed first.',
          confirmLabel: 'Force push',
          dangerous: true,
        );
        if (!confirmed || !context.mounted) return;
        await actions.push(context, repo, forceWithLease: true);
      case 'tags':
        await actions.push(context, repo, pushTags: true);
      case 'branch':
        final picked = await PushBranchDialog.show(context, ref, repo);
        if (picked == null || !context.mounted) return;
        await actions.push(
          context,
          repo,
          remote: picked.remote,
          branch: picked.branch,
        );
    }
  }
}
