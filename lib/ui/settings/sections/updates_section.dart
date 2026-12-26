import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/ui/common/app_switch.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class UpdatesSection extends ConsumerWidget {
  const UpdatesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final s = ref.watch(appSettingsProvider);
    final version = ref.watch(appVersionProvider).value;
    final flow = ref.watch(updateControllerProvider);
    final checking = flow.phase == UpdatePhase.checking;
    final failed = flow.phase == UpdatePhase.failed;
    return SingleChildScrollView(
      padding: EdgeInsets.all(spacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SettingsPageHeader(
            title: 'Updates',
            description: version != null
                ? 'Installed version: v$version'
                : 'Stay current with the latest release.',
          ),
          const SettingsSectionTitle('Automatic checks'),
          SettingsCard(
            child: SettingsRow(
              label: 'Check on startup',
              description:
                  'Quietly look for a newer release each time the app opens.',
              divider: false,
              child: Align(
                alignment: Alignment.centerLeft,
                child: AppSwitch(
                  label: 'Check on startup',
                  value: s.autoUpdateCheck,
                  onChanged: ref
                      .read(appSettingsProvider.notifier)
                      .setAutoUpdateCheck,
                ),
              ),
            ),
          ),
          const SettingsGap(),
          const SettingsSectionTitle('Manual check'),
          SettingsCard(
            padding: EdgeInsets.all(spacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AppButton(
                      kind: flow.update != null && flow.installer != null
                          ? AppButtonKind.secondary
                          : AppButtonKind.primary,
                      icon: Icons.refresh,
                      label: checking ? 'Checking…' : 'Check now',
                      onPressed: checking || flow.installing
                          ? null
                          : () => ref
                                .read(updateControllerProvider.notifier)
                                .check(),
                    ),
                    SizedBox(width: spacing.md),
                    if (flow.message != null)
                      Expanded(
                        // Selectable: it may hold a command to run by hand.
                        child: SelectableText(
                          flow.message!,
                          style: AppTypography.of(context).body.copyWith(
                            color: failed
                                ? palette.accentErr
                                : flow.update != null
                                ? palette.onAdded
                                : palette.fg2,
                          ),
                        ),
                      ),
                  ],
                ),
                if (flow.update != null) ...[
                  SizedBox(height: spacing.md),
                  Row(
                    children: [
                      if (flow.installer != null) ...[
                        ProgressButton(
                          work: switch (flow.phase) {
                            UpdatePhase.downloading => ButtonWork(
                              name: 'Downloading',
                              fraction: flow.progress == 0
                                  ? null
                                  : flow.progress,
                            ),
                            UpdatePhase.verifying => const ButtonWork(
                              name: 'Verifying',
                            ),
                            UpdatePhase.installing => const ButtonWork(
                              name: 'Installing',
                            ),
                            _ => null,
                          },
                          succeeded: flow.phase == UpdatePhase.restarting,
                          child: AppButton.primary(
                            icon: Icons.download,
                            label: failed ? 'Retry' : 'Download & install',
                            onPressed: flow.installing
                                ? null
                                : () => _confirmAndInstall(context, ref),
                          ),
                        ),
                        SizedBox(width: spacing.sm),
                      ],
                      AppButton.secondary(
                        icon: Icons.open_in_new,
                        label: 'Release page',
                        onPressed: flow.installing
                            ? null
                            : ref.read(updaterProvider).openReleasesPage,
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAndInstall(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(updateControllerProvider.notifier);
    final palette = AppPalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: 'Install update & restart',
        content: Text(
          'GitOpen will download the update, then close and reopen on the new '
          'version. Continue?',
          style: AppTypography.of(ctx).body.copyWith(color: palette.fg0),
        ),
        actions: [
          AppButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          AppButton.primary(
            label: 'Update & restart',
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    if (confirmed ?? false) await controller.install();
  }
}
