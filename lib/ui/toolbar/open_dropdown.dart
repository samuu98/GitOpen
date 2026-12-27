import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/git/remote_web_url.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/dialogs/account_switcher_dialog.dart';
import 'package:gitopen/ui/dialogs/repo_info_dialog.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/toolbar/repo_action.dart';
import 'package:url_launcher/url_launcher.dart';

/// What can be done with the repository as a whole: open it elsewhere, its
/// details, the account it uses, its path.
List<RepoActionEntry> repositoryActions(
  RepoLocation repo, {
  required List<EditorTarget> editors,
  required AuthProfile? account,
}) => [
  AppMenuItem(
    icon: Icons.folder_open,
    label: 'Show in file explorer',
    value: (context, ref) => _run(
      context,
      ref,
      () => ref.read(repoLauncherProvider).revealInFiles(repo),
    ),
  ),
  AppMenuItem(
    icon: Icons.terminal,
    label: 'Open in terminal',
    value: (context, ref) => _run(
      context,
      ref,
      () => ref.read(repoLauncherProvider).openInTerminal(repo),
    ),
  ),
  for (final editor
      in editors.isEmpty
          ? const [
              EditorTarget(
                id: 'vscode',
                displayName: 'VS Code',
                executable: 'code',
              ),
            ]
          : editors)
    AppMenuItem(
      icon: Icons.code,
      label: 'Open in ${editor.displayName}',
      value: (context, ref) => _run(
        context,
        ref,
        () => ref.read(repoLauncherProvider).openInEditor(repo, editor),
      ),
    ),
  AppMenuItem(
    icon: Icons.open_in_browser,
    label: 'Open repository on remote',
    value: (context, ref) async {
      final remotes = await ref
          .read(gitReadOperationsProvider)
          .getRemotes(repo);
      final remote =
          remotes.firstWhereOrNull((r) => r.name == 'origin') ??
          remotes.firstOrNull;
      final web = remote == null ? null : remoteWebUrl(remote.url);
      if (web == null) {
        ref
            .read(actionFeedbackProvider)
            .showActionFailure('This repository has no remote with a web page');
        return;
      }
      await launchUrl(Uri.parse(web), mode: LaunchMode.externalApplication);
    },
  ),
  const AppMenuDivider(),
  AppMenuItem(
    icon: Icons.info_outline,
    label: 'Repository details…',
    value: (context, ref) => RepoInfoDialog.show(context, repo: repo),
  ),
  AppMenuItem(
    icon: Icons.fingerprint,
    label: 'Name and email for this repository…',
    value: (context, ref) async {
      if (isOnScreen(context, repo)) {
        openSettingsSection(ref, SettingsSectionId.gitIdentity);
      }
    },
  ),
  AppMenuItem(
    icon: Icons.account_circle_outlined,
    label: 'Account: ${account?.username ?? 'none'}…',
    value: (context, ref) => _switchAccount(context, ref, repo, account),
  ),
  AppMenuItem(
    icon: Icons.copy,
    label: 'Copy repository path',
    value: (context, ref) => Clipboard.setData(ClipboardData(text: repo.path)),
  ),
];

/// The repository menu, next to the switcher.
class OpenDropdown extends ConsumerWidget {
  const OpenDropdown({required this.repo, super.key});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editors = ref.watch(availableEditorsProvider).value ?? const [];
    final account = ref.watch(repoGitProfileProvider(repo)).value;
    return AppIconButton(
      icon: Icons.more_horiz,
      tooltip: 'Repository actions',
      onPressed: () => unawaited(
        showActionMenu(
          context,
          ref,
          repositoryActions(repo, editors: editors, account: account),
        ),
      ),
    );
  }
}

Future<void> _run(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function() action,
) async {
  try {
    await action();
  } on LauncherException catch (e) {
    if (!context.mounted) return;
    ref.read(actionFeedbackProvider).showActionFailure(e.message);
  }
}

Future<void> _switchAccount(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  AuthProfile? current,
) async {
  final host =
      await ref.read(authResolverProvider).hostFromRepo(repo, 'origin') ??
      'github.com';
  if (!context.mounted) return;
  final chosen = await AccountSwitcherDialog.show(
    context,
    host: host,
    contextMessage: 'Pick which saved account this repo should use.',
    currentProfileId: current?.id,
  );
  if (chosen == null) return;
  await ref
      .read(appSettingsProvider.notifier)
      .setAuthBinding(
        accountBindingKey(repo.id.value, chosen.spec),
        chosen.id,
      );
}
