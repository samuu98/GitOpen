import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Says something over a panel, and offers what to do about it.
class ActionBand extends StatelessWidget {
  const ActionBand({required this.text, required this.actions, super.key});

  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                text,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: palette.fg0),
              ),
            ),
          ),
          for (final action in actions) ...[
            SizedBox(width: spacing.sm),
            action,
          ],
        ],
      ),
    );
  }
}
