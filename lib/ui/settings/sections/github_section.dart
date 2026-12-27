import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:url_launcher/url_launcher.dart';

class GitHubSection extends ConsumerStatefulWidget {
  const GitHubSection({required this.onSaved, super.key});
  final VoidCallback onSaved;
  @override
  ConsumerState<GitHubSection> createState() => _State();
}

class _State extends ConsumerState<GitHubSection> {
  late final TextEditingController _ctl;

  @override
  void initState() {
    super.initState();
    final s = ref.read(appSettingsProvider);
    _ctl = TextEditingController(text: s.githubClientId ?? '');
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final clientId = ref.watch(
      appSettingsProvider.select((s) => s.githubClientId),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionTitle('GitHub sign-in'),
        SettingsCard(
          padding: EdgeInsets.all(spacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Register an OAuth app on GitHub with device flow enabled. '
                'Enter its client ID to sign in.',
                style: typography.body.copyWith(color: palette.fg2),
              ),
              SizedBox(height: spacing.md),
              TextField(
                controller: _ctl,
                style: typography.body.copyWith(color: palette.fg0),
                decoration: appInputDecoration(context, label: 'Client ID'),
                onChanged: (v) => ref
                    .read(appSettingsProvider.notifier)
                    .setGithubClientId(v.isEmpty ? null : v),
              ),
              SizedBox(height: spacing.md),
              Wrap(
                spacing: spacing.sm,
                runSpacing: spacing.sm,
                children: [
                  AppButton.primary(
                    icon: Icons.login,
                    label: 'Sign in with GitHub',
                    onPressed: clientId == null || clientId.trim().isEmpty
                        ? null
                        : () async {
                            final saved = await AuthDialog.show(
                              context,
                              'github.com',
                              githubLogin: true,
                            );
                            if (mounted && saved != null) widget.onSaved();
                          },
                  ),
                  AppButton.secondary(
                    icon: Icons.open_in_new,
                    label: 'Register an OAuth app',
                    onPressed: () => launchUrl(
                      Uri.parse('https://github.com/settings/applications/new'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
