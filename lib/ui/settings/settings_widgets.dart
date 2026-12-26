import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Title strip at the top of every settings section: bold page name plus an
/// optional short description.
class SettingsPageHeader extends StatelessWidget {
  const SettingsPageHeader({required this.title, super.key, this.description});
  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: spacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: AppTypography.of(
              context,
            ).pageTitle.copyWith(color: palette.fg0),
          ),
          if (description != null) ...[
            SizedBox(height: spacing.xxs),
            Text(
              description!,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg2),
            ),
          ],
        ],
      ),
    );
  }
}

/// Title of the card that follows it.
class SettingsSectionTitle extends StatelessWidget {
  const SettingsSectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(top: spacing.xxs, bottom: spacing.sm),
      child: Text(
        text,
        style: AppTypography.of(
          context,
        ).bodyStrong.copyWith(color: palette.fg0),
      ),
    );
  }
}

/// Rounded panel used for groups of settings rows. Matches the dialog frame
/// look: chrome with a hairline.
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    required this.child,
    super.key,
    this.padding,
  });
  final Widget child;

  /// Null for the padding of a list of rows.
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Container(
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border.all(color: palette.border),
        borderRadius: AppRadii.of(context).panelRadius,
      ),
      padding: padding ?? EdgeInsets.symmetric(horizontal: spacing.lg),
      child: child,
    );
  }
}

/// Label/control row inside a [SettingsCard]. Optionally adds a hairline
/// divider below.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    required this.label,
    required this.child,
    super.key,
    this.description,
    this.divider = true,
    this.labelWidth = 240,
  });
  final String label;
  final String? description;
  final Widget child;
  final bool divider;
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Container(
      padding: EdgeInsets.symmetric(vertical: spacing.md),
      decoration: divider
          ? BoxDecoration(
              border: Border(bottom: BorderSide(color: palette.border)),
            )
          : null,
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: palette.fg0),
                ),
                if (description != null) ...[
                  SizedBox(height: spacing.xxs),
                  Padding(
                    padding: EdgeInsets.only(right: spacing.md),
                    child: Text(
                      description!,
                      style: AppTypography.of(
                        context,
                      ).meta.copyWith(color: palette.fg2),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// Vertical gap used between [SettingsCard]s.
class SettingsGap extends StatelessWidget {
  const SettingsGap({super.key});
  @override
  Widget build(BuildContext context) =>
      SizedBox(height: AppSpacing.of(context).xl);
}

/// Why the list of a section is not there, where it would be.
class SettingsHint extends StatelessWidget {
  const SettingsHint({required this.icon, required this.text, super.key});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return SettingsCard(
      padding: EdgeInsets.all(spacing.lg),
      child: Row(
        children: [
          Icon(icon, size: spacing.lg, color: palette.fg3),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Text(
              text,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg2),
            ),
          ),
        ],
      ),
    );
  }
}
