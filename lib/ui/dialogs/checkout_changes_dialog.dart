import 'package:flutter/material.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

enum CheckoutAction { discard, stash, keep }

/// Shown before a checkout when the working tree is dirty. Asks the user
/// what to do with the pending changes: discard, stash, or keep (attempt
/// checkout as-is; git will refuse if files would be overwritten).
class CheckoutChangesDialog extends StatelessWidget {
  const CheckoutChangesDialog({
    required this.targetRef,
    this.undiscardable = const [],
    super.key,
  });
  final String targetRef;

  /// Submodules with changes and nested repositories. Discard is not offered
  /// while there are any.
  final List<String> undiscardable;

  static Future<CheckoutAction?> show(
    BuildContext context,
    String targetRef, {
    List<String> undiscardable = const [],
  }) async {
    return showDialog<CheckoutAction>(
      context: context,
      builder: (_) => CheckoutChangesDialog(
        targetRef: targetRef,
        undiscardable: undiscardable,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    return AppDialog(
      title: 'Switch to "$targetRef"',
      width: AppDialog.wide,
      content: Text(
        'You have uncommitted changes. What would you like to do with them?'
        '${undiscardable.isEmpty ? '' : '\n\nThey cannot be discarded, '
                  'because this could not be undone for a submodule or a '
                  'nested repository:\n${undiscardable.join('\n')}'}',
        style: typography.body.copyWith(color: palette.fg0),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        if (undiscardable.isEmpty)
          AppButton.danger(
            label: 'Discard',
            onPressed: () => Navigator.pop(context, CheckoutAction.discard),
          ),
        AppButton.secondary(
          label: 'Stash',
          onPressed: () => Navigator.pop(context, CheckoutAction.stash),
        ),
        AppButton.primary(
          label: 'Keep & switch',
          onPressed: () => Navigator.pop(context, CheckoutAction.keep),
        ),
      ],
    );
  }
}
