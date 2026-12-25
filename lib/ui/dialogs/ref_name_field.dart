import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/application/ref_name.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Where the name of a branch or a tag is typed. It says what git would refuse
/// in it, and offers the name with dashes. The room for that is always there:
/// what is below stays under the mouse when the message comes and goes.
class RefNameField extends StatelessWidget {
  const RefNameField({
    required this.controller,
    required this.label,
    required this.taken,
    required this.onChanged,
    required this.onSubmitted,
    this.autofocus = true,
    this.error,
    super.key,
  });

  final TextEditingController controller;
  final String label;

  /// The names already in use.
  final Set<String> taken;
  final VoidCallback onChanged;
  final VoidCallback onSubmitted;
  final bool autofocus;

  /// What git answered to a name with nothing wrong in it.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final name = controller.text.trim();
    final problem = refNameProblem(name, taken: taken);
    final offered = problem == null ? null : dashedRefName(name, taken: taken);
    final spacing = AppSpacing.of(context);
    final style = AppTypography.of(context).body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: controller,
          autofocus: autofocus,
          style: style.copyWith(color: AppPalette.of(context).fg0),
          decoration: appInputDecoration(context, label: label),
          onChanged: (_) => onChanged(),
          onSubmitted: (_) => onSubmitted(),
        ),
        Stack(
          children: [
            // As tall as two lines, whatever the size of the text.
            ExcludeSemantics(
              child: Padding(
                padding: EdgeInsets.only(top: spacing.sm),
                child: Text('\n', style: style),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: switch (problem ?? error) {
                    final message? => AppDialogError(message),
                    null => const SizedBox.shrink(),
                  },
                ),
                if (offered != null)
                  Container(
                    constraints: const BoxConstraints(
                      maxWidth: AppDialog.narrow / 2,
                    ),
                    padding: EdgeInsets.only(left: spacing.sm, top: spacing.sm),
                    child: AppButton.secondary(
                      label: 'Use $offered',
                      tooltip: 'Use $offered',
                      compact: true,
                      onPressed: () {
                        controller.text = offered;
                        onChanged();
                      },
                    ),
                  ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// Around a dialog where a name is typed. Once there is one, a click outside
/// does not throw it away; Escape and Cancel still do.
class KeepsTyped extends StatelessWidget {
  const KeepsTyped({required this.typed, required this.child, super.key});

  final bool typed;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !typed,
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.pop(context),
      },
      // Keeps the keys in here when a click outside takes them from the field.
      child: FocusScope(autofocus: true, child: child),
    ),
  );
}
