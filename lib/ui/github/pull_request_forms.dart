import 'package:flutter/material.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/ui/common/app_check_row.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final class PullRequestCreateFormResult {
  const PullRequestCreateFormResult(this.request);

  final CreatePullRequestRequest request;
}

final class PullRequestEditFormResult {
  const PullRequestEditFormResult(this.request);

  final UpdatePullRequestRequest request;
}

final class PullRequestMergeFormResult {
  const PullRequestMergeFormResult(this.request);

  final MergePullRequestRequest request;
}

Future<PullRequestCreateFormResult?> showCreatePullRequestDialog(
  BuildContext context,
) {
  return showDialog<PullRequestCreateFormResult>(
    context: context,
    builder: (_) => const _CreatePullRequestDialog(),
  );
}

Future<PullRequestEditFormResult?> showEditPullRequestDialog(
  BuildContext context,
  PullRequestDetail detail,
) {
  return showDialog<PullRequestEditFormResult>(
    context: context,
    builder: (_) => _EditPullRequestDialog(detail: detail),
  );
}

Future<PullRequestMergeFormResult?> showMergePullRequestDialog(
  BuildContext context, {
  required String headSha,
}) {
  return showDialog<PullRequestMergeFormResult>(
    context: context,
    builder: (_) => _MergePullRequestDialog(headSha: headSha),
  );
}

class _CreatePullRequestDialog extends StatefulWidget {
  const _CreatePullRequestDialog();

  @override
  State<_CreatePullRequestDialog> createState() =>
      _CreatePullRequestDialogState();
}

class _CreatePullRequestDialogState extends State<_CreatePullRequestDialog> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _base = TextEditingController(text: 'main');
  final _head = TextEditingController();
  bool _draft = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _base.dispose();
    _head.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: 'Create PR',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('create-pr-title'),
            controller: _title,
            style: _fieldStyle(context),
            decoration: appInputDecoration(context, label: 'Title'),
          ),
          const _Gap(),
          TextField(
            key: const Key('create-pr-body'),
            controller: _body,
            style: _fieldStyle(context),
            minLines: 2,
            maxLines: 5,
            decoration: appInputDecoration(context, label: 'Body'),
          ),
          const _Gap(),
          TextField(
            key: const Key('create-pr-base'),
            controller: _base,
            style: _fieldStyle(context),
            decoration: appInputDecoration(context, label: 'Base branch'),
          ),
          const _Gap(),
          TextField(
            key: const Key('create-pr-head'),
            controller: _head,
            style: _fieldStyle(context),
            decoration: appInputDecoration(context, label: 'Head branch'),
          ),
          const _Gap(),
          AppCheckRow(
            label: 'Draft',
            value: _draft,
            onChanged: (value) => setState(() => _draft = value),
          ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        AppButton.secondary(
          onPressed: () => Navigator.of(context).pop(),
          label: 'Cancel',
        ),
        AppButton.primary(
          onPressed: _submit,
          label: 'Create',
        ),
      ],
    );
  }

  void _submit() {
    final title = _title.text.trim();
    final base = _base.text.trim();
    final head = _head.text.trim();
    if (title.isEmpty || base.isEmpty || head.isEmpty) {
      setState(() => _error = 'Title, base, and head are required.');
      return;
    }
    Navigator.of(context).pop(
      PullRequestCreateFormResult(
        CreatePullRequestRequest(
          title: title,
          body: _body.text.trim(),
          head: head,
          base: base,
          draft: _draft,
        ),
      ),
    );
  }
}

class _EditPullRequestDialog extends StatefulWidget {
  const _EditPullRequestDialog({required this.detail});

  final PullRequestDetail detail;

  @override
  State<_EditPullRequestDialog> createState() => _EditPullRequestDialogState();
}

class _EditPullRequestDialogState extends State<_EditPullRequestDialog> {
  late final _title = TextEditingController(text: widget.detail.title);
  late final _body = TextEditingController(text: widget.detail.body);
  late final _base = TextEditingController(text: widget.detail.baseRef);
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _base.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: 'Edit PR',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _title,
            style: _fieldStyle(context),
            decoration: appInputDecoration(context, label: 'Title'),
          ),
          const _Gap(),
          TextField(
            controller: _body,
            style: _fieldStyle(context),
            minLines: 2,
            maxLines: 5,
            decoration: appInputDecoration(context, label: 'Body'),
          ),
          const _Gap(),
          TextField(
            controller: _base,
            style: _fieldStyle(context),
            decoration: appInputDecoration(context, label: 'Base branch'),
          ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        AppButton.secondary(
          onPressed: () => Navigator.of(context).pop(),
          label: 'Cancel',
        ),
        AppButton.primary(
          onPressed: _submit,
          label: 'Save',
        ),
      ],
    );
  }

  void _submit() {
    final title = _title.text.trim();
    final base = _base.text.trim();
    if (title.isEmpty || base.isEmpty) {
      setState(() => _error = 'Title and base are required.');
      return;
    }
    Navigator.of(context).pop(
      PullRequestEditFormResult(
        UpdatePullRequestRequest(
          title: title,
          body: _body.text.trim(),
          base: base,
        ),
      ),
    );
  }
}

class _MergePullRequestDialog extends StatefulWidget {
  const _MergePullRequestDialog({required this.headSha});

  final String headSha;

  @override
  State<_MergePullRequestDialog> createState() =>
      _MergePullRequestDialogState();
}

class _MergePullRequestDialogState extends State<_MergePullRequestDialog> {
  PullRequestMergeMethod _method = PullRequestMergeMethod.merge;
  final _title = TextEditingController();
  final _message = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: 'Merge PR',
      width: AppDialog.narrow,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedChoice<PullRequestMergeMethod>(
              label: 'How to merge',
              options: const {
                PullRequestMergeMethod.merge: 'Merge',
                PullRequestMergeMethod.squash: 'Squash',
                PullRequestMergeMethod.rebase: 'Rebase',
              },
              value: _method,
              onChanged: (method) => setState(() => _method = method),
            ),
          ),
          const _Gap(),
          TextField(
            controller: _title,
            style: _fieldStyle(context),
            decoration: appInputDecoration(context, label: 'Commit title'),
          ),
          const _Gap(),
          TextField(
            controller: _message,
            style: _fieldStyle(context),
            minLines: 2,
            maxLines: 5,
            decoration: appInputDecoration(context, label: 'Commit message'),
          ),
        ],
      ),
      actions: [
        AppButton.secondary(
          onPressed: () => Navigator.of(context).pop(),
          label: 'Cancel',
        ),
        AppButton.primary(
          onPressed: () => Navigator.of(context).pop(
            PullRequestMergeFormResult(
              MergePullRequestRequest(
                sha: widget.headSha,
                method: _method,
                commitTitle: _title.text.trim(),
                commitMessage: _message.text.trim(),
              ),
            ),
          ),
          label: 'Confirm merge',
        ),
      ],
    );
  }
}

TextStyle _fieldStyle(BuildContext context) => AppTypography.of(
  context,
).body.copyWith(color: AppPalette.of(context).fg0);

/// Between two fields.
class _Gap extends StatelessWidget {
  const _Gap();

  @override
  Widget build(BuildContext context) =>
      SizedBox(height: AppSpacing.of(context).md);
}
