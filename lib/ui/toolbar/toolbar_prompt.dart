import 'package:flutter/material.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The optional action returns an error to keep the prompt open for a retry.
Future<String?> appPromptText(
  BuildContext context,
  String title, {
  required String label,
  String? initial,
  String? hint,
  String? subtitle,
  String confirmLabel = 'OK',
  Future<String?> Function(String)? submit,
}) => showDialog<String>(
  context: context,
  builder: (_) => _TextPrompt(
    title: title,
    label: label,
    initial: initial,
    hint: hint,
    subtitle: subtitle,
    confirmLabel: confirmLabel,
    submit: submit,
  ),
);

class _TextPrompt extends StatefulWidget {
  const _TextPrompt({
    required this.title,
    required this.label,
    required this.initial,
    required this.hint,
    required this.subtitle,
    required this.confirmLabel,
    required this.submit,
  });

  final String title;
  final String label;
  final String? initial;
  final String? hint;
  final String? subtitle;
  final String confirmLabel;
  final Future<String?> Function(String)? submit;

  @override
  State<_TextPrompt> createState() => _TextPromptState();
}

class _TextPromptState extends State<_TextPrompt> {
  late final _text = TextEditingController(text: widget.initial);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final value = _text.text.trim();
    if (widget.submit case final submit?) {
      setState(() {
        _busy = true;
        _error = null;
      });
      String? error;
      try {
        error = await submit(value);
      } on Object catch (failure) {
        error = errorSentence(failure);
      }
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      if (error != null) {
        setState(() {
          _busy = false;
          _error = error;
        });
        return;
      }
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AppDialog(
      title: widget.title,
      subtitle: widget.subtitle,
      width: AppDialog.narrow,
      busy: _busy,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _text,
            autofocus: true,
            enabled: !_busy,
            style: AppTypography.of(context).body.copyWith(
              color: AppPalette.of(context).fg0,
            ),
            decoration: appInputDecoration(
              context,
              label: widget.label,
              hint: widget.hint,
            ),
            onSubmitted: (_) => _confirm(),
          ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        AppButton.primary(
          label: widget.confirmLabel,
          onPressed: _busy ? null : _confirm,
        ),
      ],
    ),
  );
}
