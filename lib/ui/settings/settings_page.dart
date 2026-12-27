import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/settings/sections/about_section.dart';
import 'package:gitopen/ui/settings/sections/authentication_section.dart';
import 'package:gitopen/ui/settings/sections/general_section.dart';
import 'package:gitopen/ui/settings/sections/git_identity_section.dart';
import 'package:gitopen/ui/settings/sections/github_section.dart';
import 'package:gitopen/ui/settings/sections/keybindings_section.dart';
import 'package:gitopen/ui/settings/sections/updates_section.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

enum SettingsSectionId {
  general,
  gitIdentity,
  authentication,
  keybindings,
  github,
  updates,
  about,
}

final _sectionProvider = StateProvider<SettingsSectionId>((ref) {
  // A fresh visit through Settings starts on General.
  ref.watch(settingsOpenProvider);
  return SettingsSectionId.general;
});

void openSettingsSection(WidgetRef ref, SettingsSectionId section) {
  ref.read(settingsOpenProvider.notifier).state = true;
  ref.read(_sectionProvider.notifier).state = section;
}

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  static const _groups = <(_NavGroup, List<SettingsSectionId>)>[
    (
      _NavGroup('Application'),
      [SettingsSectionId.general, SettingsSectionId.keybindings],
    ),
    (
      _NavGroup('Identity'),
      [
        SettingsSectionId.gitIdentity,
        SettingsSectionId.authentication,
        SettingsSectionId.github,
      ],
    ),
    (_NavGroup('System'), [SettingsSectionId.updates, SettingsSectionId.about]),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(_sectionProvider);
    final palette = AppPalette.of(context);
    return ColoredBox(
      color: palette.bg1,
      child: Row(
        children: [
          _Sidebar(
            selected: selected,
            groups: _groups,
            onSelect: (s) => ref.read(_sectionProvider.notifier).state = s,
            onClose: () =>
                ref.read(settingsOpenProvider.notifier).state = false,
          ),
          Expanded(
            child: ColoredBox(
              color: palette.bg1,
              child: Align(
                alignment: Alignment.topCenter,
                child: _renderSection(selected),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _renderSection(SettingsSectionId s) {
    return switch (s) {
      SettingsSectionId.general => const GeneralSection(),
      SettingsSectionId.gitIdentity => const GitIdentitySection(),
      SettingsSectionId.authentication => const AuthenticationSection(),
      SettingsSectionId.keybindings => const KeybindingsSection(),
      SettingsSectionId.github => const GitHubSection(),
      SettingsSectionId.updates => const UpdatesSection(),
      SettingsSectionId.about => const AboutSection(),
    };
  }
}

class _NavGroup {
  const _NavGroup(this.title);
  final String title;
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.selected,
    required this.groups,
    required this.onSelect,
    required this.onClose,
  });
  final SettingsSectionId selected;
  final List<(_NavGroup, List<SettingsSectionId>)> groups;
  final ValueChanged<SettingsSectionId> onSelect;
  final VoidCallback onClose;

  static const double _width = 240;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Container(
      width: _width,
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(right: BorderSide(color: palette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(onClose: onClose),
          Divider(height: 1, thickness: 1, color: palette.border),
          Expanded(
            child: ListView(
              padding: EdgeInsets.symmetric(vertical: spacing.sm),
              children: [
                for (final (group, items) in groups) ...[
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      spacing.lg,
                      spacing.md,
                      spacing.lg,
                      spacing.xs,
                    ),
                    child: Text(
                      group.title,
                      style: AppTypography.of(
                        context,
                      ).captionStrong.copyWith(color: palette.fg2),
                    ),
                  ),
                  for (final id in items)
                    _NavItem(
                      section: id,
                      selected: id == selected,
                      onTap: () => onSelect(id),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onClose});
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        spacing.lg,
        spacing.md,
        spacing.sm,
        spacing.md,
      ),
      child: Row(
        children: [
          Icon(Icons.tune, size: spacing.regularIconSize, color: palette.fg2),
          SizedBox(width: spacing.sm),
          Text(
            'Settings',
            style: typography.title.copyWith(color: palette.fg0),
          ),
          const Spacer(),
          _CloseButton(onTap: onClose),
        ],
      ),
    );
  }
}

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppIconButton(
      icon: Icons.close,
      tooltip: 'Close settings',
      onPressed: onTap,
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.section,
    required this.selected,
    required this.onTap,
  });
  final SettingsSectionId section;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final (icon, label) = _meta(section);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: spacing.sm),
      child: AppInteractiveSurface(
        onTap: onTap,
        selected: selected,
        semanticLabel: label,
        height: spacing.listRowHeight,
        padding: EdgeInsets.symmetric(horizontal: spacing.sm),
        borderRadius: AppRadii.of(context).rowRadius,
        child: (context, visual) => Row(
          children: [
            Icon(icon, size: spacing.regularIconSize, color: visual.foreground),
            SizedBox(width: spacing.sm),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: (selected ? typography.bodyStrong : typography.body)
                    .copyWith(color: visual.foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }

  (IconData, String) _meta(SettingsSectionId s) {
    return switch (s) {
      SettingsSectionId.general => (Icons.tune, 'General'),
      SettingsSectionId.gitIdentity => (Icons.fingerprint, 'Git identity'),
      SettingsSectionId.authentication => (
        Icons.key_outlined,
        'Authentication',
      ),
      SettingsSectionId.keybindings => (Icons.keyboard_outlined, 'Keybindings'),
      SettingsSectionId.github => (Icons.code, 'GitHub'),
      SettingsSectionId.updates => (Icons.system_update, 'Updates'),
      SettingsSectionId.about => (Icons.info_outline, 'About'),
    };
  }
}
