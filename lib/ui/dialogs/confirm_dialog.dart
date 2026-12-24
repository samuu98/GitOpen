import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class ConfirmDialog extends StatelessWidget {
  const ConfirmDialog({
    required this.title,
    required this.body,
    super.key,
    this.confirmLabel,
    this.dangerous = false,
    this.hold = false,
  });
  final String title;
  final String body;
  final String? confirmLabel;
  final bool dangerous;

  /// Dangerous enough that the mouse must hold the button: see [HoldButton].
  final bool hold;

  static Future<bool> show(
    BuildContext context, {
    required String title,
    required String body,
    String? confirmLabel,
    bool dangerous = false,
    bool hold = false,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: title,
        body: body,
        confirmLabel: confirmLabel,
        dangerous: dangerous,
        hold: hold,
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final label = confirmLabel ?? 'OK';
    void confirm() => Navigator.pop(context, true);
    return AppDialog(
      title: title,
      width: AppDialog.narrow,
      content: Text(
        body,
        style: AppTypography.of(
          context,
        ).body.copyWith(color: AppPalette.of(context).fg2),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context, false),
          // Destructive confirmations default focus to the safe choice.
          autofocus: dangerous || hold,
        ),
        if (hold)
          HoldButton(label: label, onConfirmed: confirm)
        else if (dangerous)
          AppButton.danger(label: label, onPressed: confirm)
        else
          AppButton.primary(label: label, onPressed: confirm, autofocus: true),
      ],
    );
  }
}
