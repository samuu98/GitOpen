import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/settings/sections/updates_section.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class AboutSection extends ConsumerWidget {
  const AboutSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final version = ref.watch(appVersionProvider).value ?? '…';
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
            title: 'About',
          ),
          SettingsCard(
            padding: EdgeInsets.all(spacing.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppMark(size: spacing.xxl * 2),
                SizedBox(width: spacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'GitOpen',
                        style: AppTypography.of(
                          context,
                        ).pageTitle.copyWith(color: palette.fg0),
                      ),
                      SizedBox(height: spacing.xxs),
                      Text(
                        'Cross-platform desktop git client',
                        style: AppTypography.of(
                          context,
                        ).body.copyWith(color: palette.fg2),
                      ),
                      SizedBox(height: spacing.md),
                      _Meta(label: 'Version', value: version),
                      SizedBox(height: spacing.xxs),
                      const _Meta(label: 'Fork', value: 'zN3utr4l'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SettingsGap(),
          const UpdatesSection(),
          const SettingsGap(),
          const SettingsSectionTitle('Licences'),
          SettingsCard(
            padding: EdgeInsets.all(spacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Meta(label: 'GitOpen', value: 'MIT'),
                SizedBox(height: spacing.xxs),
                const _Meta(
                  label: 'Fonts',
                  value:
                      'Overpass and Overpass Mono (SIL Open Font License 1.1)',
                ),
                SizedBox(height: spacing.md),
                AppButton.secondary(
                  onPressed: () => showLicensePage(
                    context: context,
                    applicationName: 'GitOpen',
                    applicationVersion: version,
                  ),
                  label: 'View licences',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.label, required this.value});
  final String label;
  final String value;

  static const double _labelWidth = 72;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      children: [
        SizedBox(
          width: _labelWidth,
          child: Text(
            label,
            style: AppTypography.of(
              context,
            ).body.copyWith(color: palette.fg2),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: AppTypography.of(context).body.copyWith(color: palette.fg0),
          ),
        ),
      ],
    );
  }
}
