import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/settings/key_combination_capture.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class KeybindingsSection extends ConsumerWidget {
  const KeybindingsSection({super.key});

  static const _actions = [
    ('commit', 'Commit'),
    ('commitAndPush', 'Commit & Push'),
    ('undo', 'Undo Last Action'),
    ('redo', 'Redo'),
    ('fetch', 'Fetch'),
    ('pull', 'Pull'),
    ('push', 'Push'),
    ('stash', 'Stash'),
    ('newBranch', 'New branch'),
    ('amend', 'Amend'),
    ('focusMessage', 'Go to the commit message'),
    ('refresh', 'Refresh'),
    ('openRepoSelector', 'Open Repo Selector'),
    ('openSettings', 'Open Settings'),
    ('commandPalette', 'Command Palette'),
    ('searchCommits', 'Search Commits'),
    ('viewHistory', 'Show History'),
    ('viewChanges', 'Show Changes'),
    ('viewPullRequests', 'Show Pull Requests'),
    ('viewActivity', 'Show Activity'),
    ('viewLfs', 'Show Git LFS'),
    ('viewRepositories', 'Show All Repositories'),
    ('toggleBranches', 'Open or Close Branches'),
    ('showStashes', 'Show Stashes'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spacing = AppSpacing.of(context);
    final s = ref.watch(appSettingsProvider);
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
            title: 'Keybindings',
            description: 'Edit a shortcut, then press the keys it should have.',
          ),
          SettingsCard(
            child: Column(
              children: [
                for (var i = 0; i < _actions.length; i++)
                  _KeybindingRow(
                    actionId: _actions[i].$1,
                    label: _actions[i].$2,
                    keySet: s.keybindings[_actions[i].$1],
                    isLast: i == _actions.length - 1,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KeybindingRow extends ConsumerWidget {
  const _KeybindingRow({
    required this.actionId,
    required this.label,
    required this.keySet,
    required this.isLast,
  });
  final String actionId;
  final String label;
  final LogicalKeySet? keySet;
  final bool isLast;

  /// Gives the action [keys], and asks first when another one has them.
  Future<void> _assign(
    BuildContext context,
    WidgetRef ref,
    LogicalKeySet keys,
  ) async {
    final settings = ref.read(appSettingsProvider.notifier);
    final other = settings.otherActionWith(keys, actionId);
    if (other != null) {
      final name = KeybindingsSection._actions
          .firstWhere((action) => action.$1 == other, orElse: () => ('', other))
          .$2;
      final take = await ConfirmDialog.show(
        context,
        title: '${shortcutLabel(keys)} is in use',
        body: "It is the shortcut of '$name', which would be left without one.",
        confirmLabel: 'Use it here',
      );
      if (!take) return;
    }
    await settings.setKeybinding(actionId, keys);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final keysLabel = keySet == null ? 'None' : shortcutLabel(keySet!);
    return Container(
      padding: EdgeInsets.symmetric(vertical: spacing.xxs),
      decoration: isLast
          ? null
          : BoxDecoration(
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: typography.body.copyWith(color: palette.fg0),
            ),
          ),
          SizedBox(width: spacing.sm),
          SizedBox(
            width: MediaQuery.textScalerOf(context).scale(120),
            child: Text(
              keysLabel,
              style: typography.body.copyWith(
                color: keySet == null ? palette.fg2 : palette.fg0,
              ),
            ),
          ),
          SizedBox(width: spacing.sm),
          AppButton.secondary(
            label: 'Edit',
            compact: true,
            onPressed: () async {
              final captured = await showDialog<LogicalKeySet>(
                context: context,
                builder: (_) => KeyCombinationCapture(
                  initial: keySet,
                  onCaptured: (set) => Navigator.pop(context, set),
                  onCancel: () => Navigator.pop(context),
                ),
              );
              if (captured != null && context.mounted) {
                await _assign(context, ref, captured);
              }
            },
          ),
          SizedBox(width: spacing.xs),
          AppButton.secondary(
            label: 'Reset',
            compact: true,
            onPressed: () => _assign(
              context,
              ref,
              ref
                  .read(appSettingsProvider.notifier)
                  .defaultKeybinding(actionId)!,
            ),
          ),
        ],
      ),
    );
  }
}
