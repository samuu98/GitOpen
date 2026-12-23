import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class AboutSection extends ConsumerWidget {
  const AboutSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final version = ref.watch(appVersionProvider).value ?? '…';
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SettingsPageHeader(
            title: 'About',
            description: 'Build information and credits.',
          ),
          SettingsCard(
            padding: const EdgeInsets.all(20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const AppMark(size: 56),
                const SizedBox(width: 18),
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
                      const SizedBox(height: 2),
                      Text(
                        'Cross-platform desktop git client',
                        style: AppTypography.of(
                          context,
                        ).body.copyWith(color: palette.fg2),
                      ),
                      const SizedBox(height: 14),
                      _Meta(label: 'Version', value: version),
                      const SizedBox(height: 4),
                      const _Meta(label: 'License', value: 'MIT'),
                      const SizedBox(height: 4),
                      const _Meta(label: 'Fork', value: 'zN3utr4l'),
                      const SizedBox(height: 4),
                      const _Meta(
                        label: 'Fonts',
                        value:
                            'Overpass, Overpass Mono (SIL Open Font '
                            'License 1.1)',
                      ),
                      const SizedBox(height: 14),
                      TextButton(
                        onPressed: () => showLicensePage(
                          context: context,
                          applicationName: 'GitOpen',
                          applicationVersion: version,
                        ),
                        child: const Text('View licenses'),
                      ),
                    ],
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

class _Meta extends StatelessWidget {
  const _Meta({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      children: [
        SizedBox(
          width: 70,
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
