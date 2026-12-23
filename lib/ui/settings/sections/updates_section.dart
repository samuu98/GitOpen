import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class UpdatesSection extends ConsumerWidget {
  const UpdatesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final s = ref.watch(appSettingsProvider);
    final version = ref.watch(appVersionProvider).value;
    final flow = ref.watch(updateControllerProvider);
    final checking = flow.phase == UpdatePhase.checking;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 32),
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
                child: Switch(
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
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AppButton.primary(
                      icon: Icons.refresh,
                      label: checking ? 'Checking…' : 'Check now',
                      onPressed: checking || flow.installing
                          ? null
                          : ref.read(updateControllerProvider.notifier).check,
                    ),
                    const SizedBox(width: 14),
                    if (flow.message != null)
                      Expanded(
                        // Selectable: it may hold a command to run by hand.
                        child: SelectableText(
                          flow.message!,
                          style: TextStyle(
                            color: flow.update != null
                                ? palette.accentCurrent
                                : palette.fg1,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                  ],
                ),
                if (flow.update != null &&
                    flow.phase != UpdatePhase.restarting) ...[
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (flow.installer != null) ...[
                        AppButton.primary(
                          icon: Icons.download,
                          label: switch (flow.phase) {
                            UpdatePhase.downloading => 'Downloading…',
                            UpdatePhase.verifying => 'Verifying…',
                            UpdatePhase.installing => 'Installing…',
                            _ => 'Download & install',
                          },
                          onPressed: flow.installing
                              ? null
                              : () => _confirmAndInstall(context, ref),
                        ),
                        const SizedBox(width: 10),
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
                if (flow.installing &&
                    flow.phase != UpdatePhase.restarting) ...[
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: flow.progress == 0 ? null : flow.progress,
                      minHeight: 4,
                      backgroundColor: palette.bg3,
                    ),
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
          style: TextStyle(color: palette.fg1, fontSize: 12.5),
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
