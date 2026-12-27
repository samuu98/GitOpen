import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/account_emails.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/settings/sections/github_section.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/toolbar_prompt.dart';

final _profilesProvider = FutureProvider.autoDispose<List<AuthProfile>>((
  ref,
) async {
  // Watching the binding map ensures the list refreshes when a binding
  // change indirectly mutates settings; the store itself is the source
  // of truth for the profile list.
  ref.watch(appSettingsProvider.select((s) => s.authRepoBindings));
  final accounts = await ref.read(authProfileStoreProvider).list();
  return [...accounts]..sort((a, b) => a.host.compareTo(b.host));
}, retry: (_, _) => null);

class AuthenticationSection extends ConsumerWidget {
  const AuthenticationSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spacing = AppSpacing.of(context);
    final profiles = ref.watch(_profilesProvider);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        spacing.xl,
        spacing.xl,
        spacing.xl,
        spacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SettingsPageHeader(
            title: 'Authentication',
            description: 'Git uses these accounts when you fetch or push.',
          ),
          Row(
            children: [
              const SettingsSectionTitle('Saved accounts'),
              SizedBox(width: spacing.md),
              AppButton.primary(
                icon: Icons.person_add_alt_1,
                label: 'Add account',
                onPressed: () async {
                  final typed = await appPromptText(
                    context,
                    'Add account for host',
                    label: 'Host',
                    hint: 'github.com',
                    confirmLabel: 'Next',
                  );
                  if (typed == null || typed.isEmpty) return;
                  if (context.mounted) {
                    await AuthDialog.show(context, accountHost(typed) ?? typed);
                  }
                  if (context.mounted) ref.invalidate(_profilesProvider);
                },
              ),
            ],
          ),
          SizedBox(height: spacing.xs),
          profiles.when(
            loading: () => const AppLoadingState.detail(),
            error: (e, _) => AppErrorState(
              message: 'Could not read the saved accounts',
              detail: '$e',
              onRetry: () => ref.invalidate(_profilesProvider),
            ),
            data: (list) => list.isEmpty
                ? const SettingsHint(
                    icon: Icons.lock_open_outlined,
                    text: 'No saved accounts yet.',
                  )
                : SettingsCard(
                    child: Column(
                      children: [
                        for (var i = 0; i < list.length; i++)
                          _ProfileRow(
                            profile: list[i],
                            isLast: i == list.length - 1,
                            refreshKey: ref,
                          ),
                      ],
                    ),
                  ),
          ),
          const SettingsGap(),
          GitHubSection(onSaved: () => ref.invalidate(_profilesProvider)),
        ],
      ),
    );
  }
}

class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    required this.profile,
    required this.isLast,
    required this.refreshKey,
  });
  final AuthProfile profile;
  final bool isLast;
  final WidgetRef refreshKey;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final count = profile.emails.length;
    final emailSuffix = count == 0
        ? ''
        : ', $count email${count == 1 ? '' : 's'}';
    return Container(
      padding: EdgeInsets.symmetric(vertical: spacing.md),
      decoration: isLast
          ? null
          : BoxDecoration(
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
      child: Wrap(
        spacing: spacing.lg,
        runSpacing: spacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.account_circle_outlined,
                size: spacing.xl,
                color: palette.fg2,
              ),
              SizedBox(width: spacing.md),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      profile.host,
                      style: typography.bodyStrong.copyWith(
                        color: palette.fg0,
                      ),
                    ),
                    SizedBox(height: spacing.xxs),
                    Text(
                      '${profile.username}, '
                      '${_kindLabel(profile.spec)}$emailSuffix',
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: spacing.xs,
            runSpacing: spacing.xs,
            children: [
              AppButton.secondary(
                label: 'Emails…',
                compact: true,
                onPressed: () async {
                  await _EmailsDialog.show(context, profile);
                  refreshKey.invalidate(_profilesProvider);
                },
              ),
              _TestButton(profile),
              AppButton.secondary(
                label: 'Edit',
                compact: true,
                onPressed: () async {
                  await AuthDialog.show(
                    context,
                    profile.host,
                    editing: profile,
                  );
                  refreshKey.invalidate(_profilesProvider);
                },
              ),
              AppButton.danger(
                quiet: true,
                label: 'Delete',
                compact: true,
                onPressed: () async {
                  final ok = await ConfirmDialog.show(
                    context,
                    title: 'Delete account?',
                    body:
                        'Saved account ${profile.username} (${profile.host}) '
                        'will be deleted.',
                    confirmLabel: 'Delete',
                    dangerous: true,
                  );
                  if (!ok) return;
                  try {
                    await refreshKey
                        .read(authProfileStoreProvider)
                        .delete(profile.id);
                  } on Object catch (e) {
                    if (context.mounted) {
                      refreshKey
                          .read(actionFeedbackProvider)
                          .showActionFailure(
                            'Could not delete the account: '
                            '${errorSentence(e)}',
                          );
                    }
                    return;
                  }
                  final notifier = refreshKey.read(
                    appSettingsProvider.notifier,
                  );
                  final current = refreshKey
                      .read(appSettingsProvider)
                      .authRepoBindings
                      .entries
                      .where((e) => e.value == profile.id)
                      .map((e) => e.key)
                      .toList();
                  for (final repoId in current) {
                    await notifier.setAuthBinding(repoId, null);
                  }
                  refreshKey.invalidate(_profilesProvider);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _kindLabel(AuthSpec s) {
    return switch (s) {
      AuthHttpsPat() => 'HTTPS PAT',
      AuthHttpsBasic() => 'HTTPS Basic',
      AuthSsh() => 'SSH Key',
      AuthGitHubOauth() => 'GitHub OAuth',
      AuthSystemDefault() => 'System default',
    };
  }
}

/// Asks the host whether it takes an account. Off while it waits for the
/// answer.
class _TestButton extends ConsumerStatefulWidget {
  const _TestButton(this.profile);
  final AuthProfile profile;

  @override
  ConsumerState<_TestButton> createState() => _TestButtonState();
}

class _TestButtonState extends ConsumerState<_TestButton> {
  bool _testing = false;

  Future<void> _test() async {
    setState(() => _testing = true);
    final result = await ref
        .read(credentialTesterProvider)
        .test(widget.profile);
    if (!mounted) return;
    setState(() => _testing = false);
    final feedback = ref.read(actionFeedbackProvider);
    switch (result.ok) {
      case true:
        feedback.showActionSuccess(result.message);
      case false:
        feedback.showActionFailure(result.message);
      case null:
        feedback.showActionFailure(result.message, label: 'Account not tested');
    }
  }

  @override
  Widget build(BuildContext context) => AppButton.secondary(
    label: 'Test',
    compact: true,
    onPressed: _testing ? null : _test,
  );
}

/// Manage the emails associated with an account: list + remove, add by hand,
/// or refresh from the GitHub API. Persists via the store on Save.
class _EmailsDialog extends ConsumerStatefulWidget {
  const _EmailsDialog({required this.profile});
  final AuthProfile profile;

  static Future<void> show(BuildContext context, AuthProfile profile) {
    return showDialog<void>(
      context: context,
      builder: (_) => _EmailsDialog(profile: profile),
    );
  }

  @override
  ConsumerState<_EmailsDialog> createState() => _EmailsDialogState();
}

class _EmailsDialogState extends ConsumerState<_EmailsDialog> {
  late final Set<String> _emails = {...widget.profile.emails};
  final _addCtl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _addCtl.dispose();
    super.dispose();
  }

  void _add() {
    final e = _addCtl.text.trim().toLowerCase();
    if (e.isEmpty) return;
    setState(() {
      _emails.add(e);
      _addCtl.clear();
    });
  }

  Future<void> _refresh() async {
    setState(() => _busy = true);
    final fetched = await populatedEmails(
      host: widget.profile.host,
      spec: widget.profile.spec,
      current: _emails,
      fetch: (token) async =>
          (await ref.read(gitHubUserServiceProvider).fetchAccount(token))
              .emails,
    );
    if (!mounted) return;
    setState(() {
      _emails
        ..clear()
        ..addAll(fetched);
      _busy = false;
    });
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(authProfileStoreProvider)
          .upsert(
            id: widget.profile.id,
            host: widget.profile.host,
            username: widget.profile.username,
            spec: widget.profile.spec,
            emails: _emails,
          );
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Save failed: ${errorSentence(e)}';
      });
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final canRefresh =
        githubApiToken(widget.profile.spec) != null &&
        sameHost(widget.profile.host, 'github.com');
    return AppDialog(
      title: 'Emails for ${widget.profile.username}',
      subtitle:
          'Used to auto-select this account for repos whose git '
          'user.email matches.',
      busy: _busy,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_emails.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: spacing.sm),
              child: Text(
                'No emails yet.',
                style: typography.meta.copyWith(color: palette.fg2),
              ),
            )
          else
            for (final e in _emails)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      e,
                      overflow: TextOverflow.ellipsis,
                      style: typography.body.copyWith(color: palette.fg0),
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.close,
                    tooltip: 'Remove $e',
                    onPressed: () => setState(() => _emails.remove(e)),
                  ),
                ],
              ),
          SizedBox(height: spacing.md),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _addCtl,
                  style: typography.body.copyWith(color: palette.fg0),
                  decoration: appInputDecoration(context, label: 'Add email'),
                  onSubmitted: (_) => _add(),
                ),
              ),
              SizedBox(width: spacing.sm),
              AppButton.secondary(label: 'Add', onPressed: _add),
            ],
          ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        if (canRefresh)
          AppButton.secondary(
            label: 'Refresh from GitHub',
            onPressed: _busy ? null : _refresh,
          ),
        AppButton.secondary(
          label: 'Cancel',
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        AppButton.primary(label: 'Save', onPressed: _busy ? null : _save),
      ],
    );
  }
}
