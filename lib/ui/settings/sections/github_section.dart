import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:url_launcher/url_launcher.dart';

class GitHubSection extends ConsumerStatefulWidget {
  const GitHubSection({super.key});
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
            title: 'GitHub',
            description: 'OAuth integration for in-app sign-in.',
          ),
          const SettingsSectionTitle('OAuth Device Flow'),
          SettingsCard(
            padding: EdgeInsets.all(spacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'To enable in-app GitHub sign-in, register an OAuth App on '
                  'GitHub (any callback URL works — Device Flow ignores it) '
                  'and paste the Client ID below.',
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
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton.secondary(
                    icon: Icons.open_in_new,
                    label: 'Register a new OAuth App on GitHub',
                    onPressed: () => launchUrl(
                      Uri.parse('https://github.com/settings/applications/new'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
