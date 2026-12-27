import 'package:flutter/material.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Palette-aware modal frame used across the app. Replaces bare
/// [AlertDialog]/[Dialog] usages so every modal has matching chrome —
/// header band, separator, padded body, and a footer action row.
class AppDialog extends StatelessWidget {
  const AppDialog({
    required this.title,
    required this.content,
    super.key,
    this.actions = const [],
    this.subtitle,
    this.width = regular,
    this.contentPadding,
    this.busy = false,
  });

  /// A question or a field or two.
  static const double narrow = 420;
  static const double regular = 460;

  /// Lists.
  static const double wide = 600;

  /// Code beside code.
  static const double widest = 920;

  static const double _elevation = 12;

  final String title;
  final String? subtitle;
  final Widget content;
  final List<Widget> actions;
  final double width;

  /// Null for the padding of every dialog.
  final EdgeInsetsGeometry? contentPadding;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final radii = AppRadii.of(context);
    final spacing = AppSpacing.of(context);
    return Dialog(
      backgroundColor: palette.bg2,
      elevation: _elevation,
      // The ground of the actions stays inside the rounded corners.
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: radii.dialogRadius,
        side: BorderSide(color: palette.border),
      ),
      child: SizedBox(
        width: width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                spacing.lg,
                spacing.lg,
                spacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: typography.title.copyWith(color: palette.fg0),
                  ),
                  if (subtitle != null) ...[
                    SizedBox(height: spacing.xxs),
                    Text(
                      subtitle!,
                      style: typography.body.copyWith(color: palette.fg2),
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 1, thickness: 1, color: palette.border),
            Flexible(
              child: SingleChildScrollView(
                child: Padding(
                  padding: contentPadding ?? EdgeInsets.all(spacing.lg),
                  child: content,
                ),
              ),
            ),
            if (actions.isNotEmpty) ...[
              Divider(height: 1, thickness: 1, color: palette.border),
              Container(
                color: palette.bg1,
                padding: EdgeInsets.symmetric(
                  horizontal: spacing.lg,
                  vertical: spacing.md,
                ),
                child: Row(
                  children: [
                    if (busy) ...[
                      const AppMark(working: true),
                      SizedBox(width: spacing.sm),
                    ],
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: spacing.sm,
                        runSpacing: spacing.sm,
                        children: actions,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// What went wrong, inside the dialog it stopped.
class AppDialogError extends StatelessWidget {
  const AppDialogError(this.message, {super.key});
  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(top: spacing.sm),
      child: Semantics(
        liveRegion: true,
        child: Text(
          errorSentence(message),
          style: AppTypography.of(
            context,
          ).body.copyWith(color: palette.accentErr),
        ),
      ),
    );
  }
}

/// Visual variants for [AppButton].
enum AppButtonKind { primary, secondary, danger, warning }

/// Button that adapts to the app palette and three semantic kinds.
/// Use as the action in [AppDialog].
class AppButton extends StatelessWidget {
  const AppButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.kind = AppButtonKind.secondary,
    this.icon,
    this.autofocus = false,
    this.selected = false,
    this.compact = false,
    this.tooltip,
    this.visualStates = const {},
  }) : semanticLabel = null,
       fill = null;

  const AppButton.primary({
    required this.label,
    required this.onPressed,
    super.key,
    this.icon,
    this.autofocus = false,
    this.selected = false,
    this.compact = false,
    this.tooltip,
    this.visualStates = const {},
  }) : kind = AppButtonKind.primary,
       semanticLabel = null,
       fill = null;

  const AppButton.secondary({
    required this.label,
    required this.onPressed,
    super.key,
    this.icon,
    this.autofocus = false,
    this.selected = false,
    this.compact = false,
    this.tooltip,
    this.visualStates = const {},
  }) : kind = AppButtonKind.secondary,
       semanticLabel = null,
       fill = null;

  const AppButton.danger({
    required this.label,
    required this.onPressed,
    super.key,
    bool quiet = false,
    this.semanticLabel,
    this.fill,
    this.icon,
    this.autofocus = false,
    this.selected = false,
    this.compact = false,
    this.tooltip,
    this.visualStates = const {},
  }) : kind = quiet ? AppButtonKind.warning : AppButtonKind.danger;
  final String label;
  final VoidCallback? onPressed;
  final AppButtonKind kind;
  final IconData? icon;
  final bool autofocus;
  final bool selected;
  final bool compact;
  final String? tooltip;
  final Set<WidgetState> visualStates;

  /// What a screen reader says, when it is not the [label].
  final String? semanticLabel;

  /// How much of the button is filled from its left, while it is held.
  final Animation<double>? fill;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final (bg, fg, border) = switch (kind) {
      AppButtonKind.primary => (
        palette.accentCurrent,
        palette.onAccentCurrent,
        palette.accentCurrent,
      ),
      AppButtonKind.warning => (
        palette.bg3,
        palette.accentErr,
        palette.borderStrong,
      ),
      AppButtonKind.danger => (
        palette.accentErr,
        palette.onAccentErr,
        palette.accentErr,
      ),
      AppButtonKind.secondary => (
        palette.bg3,
        palette.fg0,
        palette.borderStrong,
      ),
    };
    final padding = EdgeInsets.symmetric(horizontal: spacing.md);
    return AppInteractiveSurface(
      onTap: onPressed,
      semanticLabel: semanticLabel ?? label,
      tooltip: tooltip,
      selected: selected,
      autofocus: autofocus,
      visualStates: visualStates,
      height: compact
          ? spacing.compactControlHeight
          : spacing.regularControlHeight,
      padding: fill == null ? padding : null,
      alignment: null,
      baseColor: bg,
      hoverColor:
          kind == AppButtonKind.secondary || kind == AppButtonKind.warning
          ? palette.bg4
          : Color.lerp(bg, palette.fg0, 0.12),
      foregroundColor: fg,
      borderColor: border,
      // The ring of the others is as light as the red it would be drawn on.
      focusColor: kind == AppButtonKind.danger ? palette.fg0 : null,
      child: (context, visual) {
        final words = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: spacing.regularIconSize,
                color: visual.foreground,
              ),
              SizedBox(width: spacing.xs),
            ],
            Flexible(
              child: Padding(
                // Overpass sits high in its box.
                padding: const EdgeInsets.only(top: 1),
                child: MagneticLabel(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (kind == AppButtonKind.secondary
                                ? AppTypography.of(context).body
                                : AppTypography.of(context).bodyStrong)
                            .copyWith(color: visual.foreground),
                  ),
                ),
              ),
            ),
          ],
        );
        final fill = this.fill;
        if (fill == null) return words;
        return Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: AppRadii.of(context).signRadius,
                child: MatrixTransition(
                  animation: fill,
                  alignment: Alignment.centerLeft,
                  onTransform: (held) => Matrix4.diagonal3Values(held, 1, 1),
                  child: ColoredBox(
                    color: kind == AppButtonKind.warning
                        ? palette.removedBg
                        : Color.lerp(bg, palette.fg0, 0.4)!,
                  ),
                ),
              ),
            ),
            Padding(
              padding: padding,
              child: ExcludeSemantics(child: words),
            ),
          ],
        );
      },
    );
  }
}

/// Drop-in palette-aware [TextField] decoration used by app dialogs so the
/// labels/borders match the rest of the chrome.
InputDecoration appInputDecoration(
  BuildContext context, {
  required String label,
  String? hint,
}) {
  final palette = AppPalette.of(context);
  final radii = AppRadii.of(context);
  final spacing = AppSpacing.of(context);
  final typography = AppTypography.of(context);
  return InputDecoration(
    labelText: label,
    hintText: hint,
    isDense: true,
    labelStyle: typography.body.copyWith(color: palette.fg2),
    // Material draws the raised label at three quarters of its size.
    floatingLabelStyle: typography.title.copyWith(
      color: palette.fg2,
      fontWeight: FontWeight.w400,
      fontVariations: const [],
    ),
    hintStyle: typography.body.copyWith(color: palette.fg2),
    contentPadding: EdgeInsets.all(spacing.md),
    filled: true,
    fillColor: palette.bg1,
    border: OutlineInputBorder(
      borderRadius: radii.controlRadius,
      borderSide: BorderSide(color: palette.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: radii.controlRadius,
      borderSide: BorderSide(color: palette.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: radii.controlRadius,
      borderSide: BorderSide(color: palette.accentCurrent, width: 1.2),
    ),
  );
}
