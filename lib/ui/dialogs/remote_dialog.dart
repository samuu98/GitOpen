import 'package:flutter/material.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

enum RemoteDialogMode { add, editUrl, rename }

class RemoteDialogResult {
  const RemoteDialogResult({required this.name, required this.url});
  final String name;
  final String url;
}

class RemoteDialog extends StatefulWidget {
  const RemoteDialog({
    required this.mode,
    super.key,
    this.initialName,
    this.initialUrl,
    this.reason,
  });
  final RemoteDialogMode mode;
  final String? initialName;
  final String? initialUrl;
  final String? reason;

  static Future<RemoteDialogResult?> showAdd(
    BuildContext context, {
    String? reason,
  }) => showDialog<RemoteDialogResult>(
    context: context,
    builder: (_) => RemoteDialog(mode: RemoteDialogMode.add, reason: reason),
  );

  static Future<RemoteDialogResult?> showEditUrl(
    BuildContext context,
    String name,
    String currentUrl,
  ) => showDialog<RemoteDialogResult>(
    context: context,
    builder: (_) => RemoteDialog(
      mode: RemoteDialogMode.editUrl,
      initialName: name,
      initialUrl: currentUrl,
    ),
  );

  static Future<RemoteDialogResult?> showRename(
    BuildContext context,
    String currentName,
  ) => showDialog<RemoteDialogResult>(
    context: context,
    builder: (_) => RemoteDialog(
      mode: RemoteDialogMode.rename,
      initialName: currentName,
    ),
  );

  @override
  State<RemoteDialog> createState() => _RemoteDialogState();
}

class _RemoteDialogState extends State<RemoteDialog> {
  late final TextEditingController _nameCtl = TextEditingController(
    text: widget.initialName ?? '',
  );
  late final TextEditingController _urlCtl = TextEditingController(
    text: widget.initialUrl ?? '',
  );

  @override
  void dispose() {
    _nameCtl.dispose();
    _urlCtl.dispose();
    super.dispose();
  }

  String get _title => switch (widget.mode) {
    RemoteDialogMode.add => 'Add remote',
    RemoteDialogMode.editUrl => 'Edit remote URL',
    RemoteDialogMode.rename => 'Rename remote',
  };

  String get _confirmLabel => switch (widget.mode) {
    RemoteDialogMode.add => 'Add',
    RemoteDialogMode.editUrl => 'Save',
    RemoteDialogMode.rename => 'Rename',
  };

  bool get _hasCredential => splitUrlCredential(_urlCtl.text).auth != null;

  bool get _valid {
    if (_hasCredential) return false;
    final name = _nameCtl.text.trim();
    final url = _urlCtl.text.trim();
    switch (widget.mode) {
      case RemoteDialogMode.add:
        return name.isNotEmpty && !name.contains(' ') && url.isNotEmpty;
      case RemoteDialogMode.editUrl:
        return url.isNotEmpty;
      case RemoteDialogMode.rename:
        return name.isNotEmpty &&
            !name.contains(' ') &&
            name != widget.initialName;
    }
  }

  void _submit() {
    if (!_valid) return;
    Navigator.pop(
      context,
      RemoteDialogResult(
        name: _nameCtl.text.trim(),
        url: _urlCtl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final showName = widget.mode != RemoteDialogMode.editUrl;
    final showUrl = widget.mode != RemoteDialogMode.rename;
    final nameEnabled = widget.mode != RemoteDialogMode.editUrl;

    return AppDialog(
      title: _title,
      subtitle: widget.reason,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showName)
            TextField(
              controller: _nameCtl,
              autofocus: widget.mode != RemoteDialogMode.editUrl,
              enabled: nameEnabled,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'Name',
                hint: 'origin',
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
          if (showName && showUrl) SizedBox(height: spacing.md),
          if (showUrl)
            TextField(
              controller: _urlCtl,
              autofocus: widget.mode == RemoteDialogMode.editUrl,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'URL',
                hint: 'https://github.com/user/repo.git',
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
          if (_hasCredential) const AppDialogError(urlCredentialMessage),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        AppButton.primary(
          label: _confirmLabel,
          onPressed: _valid ? _submit : null,
        ),
      ],
    );
  }
}
