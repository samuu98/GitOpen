import 'package:flutter/material.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Shown under a truncated file diff: explains the cap and offers the
/// uncapped single-file fetch.
class TruncatedDiffBanner extends StatelessWidget {
  const TruncatedDiffBanner({required this.onLoadFull, super.key});
  final VoidCallback onLoadFull;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: spacing.md,
        vertical: spacing.xxs,
      ),
      color: palette.bg3,
      child: Row(
        children: [
          Icon(
            Icons.unfold_more,
            size: spacing.regularIconSize,
            color: palette.fg2,
          ),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Text(
              'Large diff truncated for performance.',
              style: typography.meta.copyWith(color: palette.fg2),
            ),
          ),
          AppButton.secondary(
            label: 'Load full diff',
            onPressed: onLoadFull,
            compact: true,
          ),
        ],
      ),
    );
  }
}
