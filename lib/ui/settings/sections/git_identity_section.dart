import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git_identity/git_identity.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final _activeRepoIdentityProvider = FutureProvider.autoDispose
    .family<({String? name, String? email}), RepoLocation>(
      (ref, repo) async {
        return ref.watch(gitIdentityServiceProvider).readEffective(repo);
      },
    );

class GitIdentitySection extends ConsumerWidget {
  const GitIdentitySection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spacing = AppSpacing.of(context);
    final settings = ref.watch(appSettingsProvider);
    final activeId = ref.watch(activeWorkspaceIdProvider);
    final workspaces = ref.watch(workspaceManagerProvider);
    final activeRepo = activeId == null
        ? null
        : workspaces
              .firstWhereOrNull((w) => w.location.id == activeId)
              ?.location;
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
            title: 'Git identity',
            description:
                'Author name and email used for new commits. Each repository '
                'can override the global default.',
          ),
          const SettingsSectionTitle('Current repository'),
          if (activeRepo == null)
            const SettingsHint(
              icon: Icons.folder_off_outlined,
              text:
                  'Open a repository to view or change its committer identity.',
            )
          else
            _CurrentIdentityCard(repo: activeRepo),
          const SettingsGap(),
          const SettingsSectionTitle('Saved profiles'),
          if (settings.gitIdentities.isEmpty)
            const SettingsHint(
              icon: Icons.fingerprint,
              text:
                  'No profiles yet: add one below to switch identities '
                  'quickly.',
            )
          else
            SettingsCard(
              child: Column(
                children: [
                  for (var i = 0; i < settings.gitIdentities.length; i++)
                    _ProfileTile(
                      index: i,
                      identity: settings.gitIdentities[i],
                      activeRepo: activeRepo,
                      isLast: i == settings.gitIdentities.length - 1,
                    ),
                ],
              ),
            ),
          const SettingsGap(),
          const SettingsSectionTitle('Add a new profile'),
          const _AddProfileForm(),
        ],
      ),
    );
  }
}

class _CurrentIdentityCard extends ConsumerWidget {
  const _CurrentIdentityCard({required this.repo});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final async = ref.watch(_activeRepoIdentityProvider(repo));
    return SettingsCard(
      padding: EdgeInsets.all(spacing.lg),
      child: async.when(
        loading: () => const AppLoadingState.detail(),
        error: (e, _) => AppErrorState(
          message: 'Could not read the identity',
          detail: '$e',
          onRetry: () => ref.invalidate(_activeRepoIdentityProvider(repo)),
        ),
        data: (id) {
          final name = id.name ?? '(not set)';
          final email = id.email ?? '(not set)';
          return Row(
            children: [
              AuthorAvatar(name: name, email: email, size: spacing.xxl),
              SizedBox(width: spacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: typography.bodyStrong.copyWith(color: palette.fg0),
                    ),
                    SizedBox(height: spacing.xxs),
                    Text(
                      email,
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                    SizedBox(height: spacing.xxs),
                    Text(
                      'The values in use here: the local config wins over '
                      'the global one.',
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ProfileTile extends ConsumerWidget {
  const _ProfileTile({
    required this.index,
    required this.identity,
    required this.activeRepo,
    required this.isLast,
  });
  final int index;
  final GitIdentity identity;
  final RepoLocation? activeRepo;
  final bool isLast;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Container(
      padding: EdgeInsets.symmetric(vertical: spacing.md),
      decoration: isLast
          ? null
          : BoxDecoration(
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
      child: Row(
        children: [
          AuthorAvatar(
            name: identity.name,
            email: identity.email,
            size: spacing.xxl,
          ),
          SizedBox(width: spacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  identity.label,
                  style: typography.bodyStrong.copyWith(color: palette.fg0),
                ),
                SizedBox(height: spacing.xxs),
                Text(
                  '${identity.name} <${identity.email}>',
                  style: AppTypography.of(
                    context,
                  ).meta.copyWith(color: palette.fg2),
                ),
              ],
            ),
          ),
          if (activeRepo != null) ...[
            AppButton.secondary(
              label: 'Apply to repo',
              compact: true,
              icon: Icons.check,
              onPressed: () => _apply(context, ref, activeRepo!),
            ),
            SizedBox(width: spacing.xs),
          ],
          AppButton.danger(
            quiet: true,
            label: 'Remove',
            compact: true,
            onPressed: () =>
                ref.read(appSettingsProvider.notifier).removeGitIdentity(index),
          ),
        ],
      ),
    );
  }

  Future<void> _apply(
    BuildContext context,
    WidgetRef ref,
    RepoLocation repo,
  ) async {
    final svc = ref.read(gitIdentityServiceProvider);
    try {
      await svc.setLocal(repo, identity.name, identity.email);
      ref.invalidate(_activeRepoIdentityProvider(repo));
      if (!context.mounted) return;
      ref
          .read(actionFeedbackProvider)
          .showActionSuccess('Applied "${identity.label}" to this repo');
    } on Object catch (e) {
      if (!context.mounted) return;
      ref
          .read(actionFeedbackProvider)
          .showActionFailure('Failed to apply: ${errorSentence(e)}');
    }
  }
}

class _AddProfileForm extends ConsumerStatefulWidget {
  const _AddProfileForm();

  @override
  ConsumerState<_AddProfileForm> createState() => _AddProfileFormState();
}

class _AddProfileFormState extends ConsumerState<_AddProfileForm> {
  final _label = TextEditingController();
  final _name = TextEditingController();
  final _email = TextEditingController();

  @override
  void dispose() {
    _label.dispose();
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return SettingsCard(
      padding: EdgeInsets.all(spacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Field(
            label: 'Label',
            controller: _label,
            hint: 'e.g. Work',
            onChanged: () => setState(() {}),
          ),
          _Field(
            label: 'Name',
            controller: _name,
            hint: 'Full Name',
            onChanged: () => setState(() {}),
          ),
          _Field(
            label: 'Email',
            controller: _email,
            hint: 'name@example.com',
            onChanged: () => setState(() {}),
          ),
          SizedBox(height: spacing.sm),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton.primary(
              icon: Icons.add,
              label: 'Save profile',
              onPressed: _canSave() ? _save : null,
            ),
          ),
        ],
      ),
    );
  }

  bool _canSave() {
    return _label.text.trim().isNotEmpty &&
        _name.text.trim().isNotEmpty &&
        _email.text.trim().isNotEmpty;
  }

  Future<void> _save() async {
    await ref
        .read(appSettingsProvider.notifier)
        .addGitIdentity(
          GitIdentity(
            label: _label.text.trim(),
            name: _name.text.trim(),
            email: _email.text.trim(),
          ),
        );
    if (!mounted) return;
    _label.clear();
    _name.clear();
    _email.clear();
    setState(() {});
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.hint,
    required this.controller,
    required this.onChanged,
  });
  final String label;
  final String hint;
  final TextEditingController controller;
  final VoidCallback onChanged;

  static const double _labelWidth = 80;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: spacing.sm),
      child: Row(
        children: [
          SizedBox(
            width: _labelWidth,
            child: Text(
              label,
              style: typography.body.copyWith(color: palette.fg2),
            ),
          ),
          Expanded(
            child: TextField(
              controller: controller,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(context, label: '', hint: hint),
              onChanged: (_) => onChanged(),
            ),
          ),
        ],
      ),
    );
  }
}
