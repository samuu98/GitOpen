import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A button of the bar with a narrow caret attached, which opens its menu.
class ToolbarSplitButton extends StatelessWidget {
  const ToolbarSplitButton({
    required this.icon,
    required this.label,
    required this.count,
    required this.semanticLabel,
    required this.tooltip,
    required this.onTap,
    required this.menuTooltip,
    required this.onMenu,
    super.key,
    this.filled = false,
  });

  final LineIcons icon;
  final String label;

  /// Shown after the label when it is not zero.
  final int count;
  final String semanticLabel;
  final String tooltip;

  /// Null turns off the button and its caret.
  final VoidCallback? onTap;
  final String menuTooltip;
  final void Function(BuildContext caret) onMenu;

  /// Painted in the accent: there is something to do.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final corner = Radius.circular(AppRadii.of(context).control);
    final ground = filled ? palette.accentCurrent : palette.bg3;
    final ink = filled ? palette.onAccentCurrent : palette.fg0;
    final hover = filled ? null : palette.bg4;
    final ring = filled ? palette.onAccentCurrent : null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppInteractiveSurface(
          onTap: onTap,
          tooltip: tooltip,
          semanticLabel: semanticLabel,
          height: spacing.compactControlHeight,
          alignment: null,
          baseColor: ground,
          hoverColor: hover,
          foregroundColor: ink,
          focusColor: ring,
          borderRadius: BorderRadius.horizontal(left: corner),
          padding: const EdgeInsets.only(left: 10, right: 4),
          child: (context, visual) => ConstrainedBox(
            // Room for the words of its progress, which has the same width.
            constraints: BoxConstraints(
              minWidth: MediaQuery.textScalerOf(context).scale(58),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                LineIcon(icon, size: 15, color: visual.foreground),
                const SizedBox(width: 7),
                ExcludeSemantics(
                  child: Text(
                    count == 0 ? label : '$label $count',
                    style: (filled ? typography.bodyStrong : typography.body)
                        .copyWith(color: visual.foreground),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 1),
        Builder(
          builder: (context) => AppInteractiveSurface(
            onTap: onTap == null ? null : () => onMenu(context),
            tooltip: menuTooltip,
            semanticLabel: menuTooltip,
            height: spacing.compactControlHeight,
            width: spacing.compactControlHeight,
            baseColor: ground,
            hoverColor: hover,
            foregroundColor: ink,
            focusColor: ring,
            borderRadius: BorderRadius.horizontal(right: corner),
            child: (context, visual) => Icon(
              Icons.expand_more,
              size: spacing.compactIconSize,
              color: visual.foreground,
            ),
          ),
        ),
      ],
    );
  }
}
