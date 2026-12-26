import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A choice that is on or off, checked by a click anywhere on its row.
class AppCheckRow extends StatelessWidget {
  const AppCheckRow({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
    this.detail,
    this.semanticLabel,
    this.indented = false,
  });

  final String label;

  /// What to know before choosing, under the label.
  final String? detail;
  final bool value;

  /// Null when it cannot be changed.
  final ValueChanged<bool>? onChanged;

  /// What a screen reader says, when it is not the [label].
  final String? semanticLabel;

  /// Whether it depends on the row above.
  final bool indented;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final onChanged = this.onChanged;
    return MergeSemantics(
      child: Semantics(
        checked: value,
        child: AppInteractiveSurface(
          onTap: onChanged == null ? null : () => onChanged(!value),
          semanticLabel: semanticLabel ?? label,
          alignment: Alignment.centerLeft,
          padding: EdgeInsets.fromLTRB(
            indented ? spacing.xxl : spacing.xs,
            spacing.xs,
            spacing.xs,
            spacing.xs,
          ),
          child: (context, visual) => Row(
            children: [
              Icon(
                value ? Icons.check_box : Icons.check_box_outline_blank,
                size: spacing.lg,
                color: value && onChanged != null
                    ? palette.accentCurrent
                    : visual.foreground,
              ),
              SizedBox(width: spacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: typography.body.copyWith(color: visual.foreground),
                    ),
                    if (detail case final detail?)
                      Text(
                        detail,
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
