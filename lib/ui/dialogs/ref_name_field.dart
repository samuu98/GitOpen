import 'package:flutter/material.dart';
import 'package:gitopen/application/ref_name.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Where the name of a branch or a tag is typed. It says what git would refuse
/// in it, and offers the name with dashes.
class RefNameField extends StatelessWidget {
  const RefNameField({
    required this.controller,
    required this.label,
    required this.taken,
    required this.onChanged,
    required this.onSubmitted,
    this.autofocus = true,
    super.key,
  });

  final TextEditingController controller;
  final String label;

  /// The names already in use.
  final Set<String> taken;
  final VoidCallback onChanged;
  final VoidCallback onSubmitted;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final name = controller.text.trim();
    final problem = refNameProblem(name, taken: taken);
    final offered = problem == null ? null : dashedRefName(name, taken: taken);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: controller,
          autofocus: autofocus,
          style: AppTypography.of(
            context,
          ).body.copyWith(color: AppPalette.of(context).fg0),
          decoration: appInputDecoration(context, label: label),
          onChanged: (_) => onChanged(),
          onSubmitted: (_) => onSubmitted(),
        ),
        if (problem != null) AppDialogError(problem),
        if (offered != null) ...[
          SizedBox(height: AppSpacing.of(context).xs),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton.secondary(
              label: 'Use $offered',
              compact: true,
              onPressed: () {
                controller.text = offered;
                onChanged();
              },
            ),
          ),
        ],
      ],
    );
  }
}
