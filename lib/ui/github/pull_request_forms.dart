import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/ui/common/app_check_row.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/stacked_pull_requests.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final class PullRequestMergeFormResult {
  const PullRequestMergeFormResult(this.request);

  final MergePullRequestRequest request;
}

/// The pull request [send] made, or null when it was given up. Open, with what
/// was typed and why it failed, until [send] succeeds. It starts from [head]
/// with [title], and goes into [base], or for a branch of [stacked] into the
/// one it stands on.
Future<PullRequestDetail?> showCreatePullRequestDialog(
  BuildContext context, {
  required Future<PullRequestDetail> Function(CreatePullRequestRequest) send,
  Map<String, StackedHead> stacked = const {},
  String? head,
  bool isHeadOnServer = true,
  String base = 'main',
  String title = '',
}) {
  return showDialog<PullRequestDetail>(
    context: context,
    builder: (_) => _CreatePullRequestDialog(
      send: send,
      stacked: stacked,
      head: head,
      isHeadOnServer: isHeadOnServer,
      base: base,
      title: title,
    ),
  );
}

/// As [showCreatePullRequestDialog], for the changes to [detail].
Future<PullRequestDetail?> showEditPullRequestDialog(
  BuildContext context,
  PullRequestDetail detail, {
  required Future<PullRequestDetail> Function(UpdatePullRequestRequest) send,
}) {
  return showDialog<PullRequestDetail>(
    context: context,
    builder: (_) => _EditPullRequestDialog(detail: detail, send: send),
  );
}

Future<PullRequestMergeFormResult?> showMergePullRequestDialog(
  BuildContext context, {
  required PullRequestDetail detail,
  required GitHubPrKey pull,
}) {
  return showDialog<PullRequestMergeFormResult>(
    context: context,
    builder: (_) => Consumer(
      builder: (_, ref, _) => _MergePullRequestDialog(
        detail: detail,
        warnings: mergeWarnings(ref, pull, detail.headSha),
      ),
    ),
  );
}

/// A form that stays open until GitHub has taken it.
mixin _SendsPullRequest<T extends StatefulWidget> on State<T> {
  bool _isSending = false;
  String? _error;

  Future<void> _send(Future<PullRequestDetail> Function() send) async {
    setState(() {
      _isSending = true;
      _error = null;
    });
    try {
      final sent = await send();
      if (mounted) Navigator.of(context).pop(sent);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _isSending = false;
        _error = errorSentence(e);
      });
    }
  }
}

class _CreatePullRequestDialog extends StatefulWidget {
  const _CreatePullRequestDialog({
    required this.send,
    required this.stacked,
    required this.head,
    required this.isHeadOnServer,
    required this.base,
    required this.title,
  });

  final Future<PullRequestDetail> Function(CreatePullRequestRequest) send;
  final Map<String, StackedHead> stacked;
  final String? head;
  final bool isHeadOnServer;
  final String base;
  final String title;

  @override
  State<_CreatePullRequestDialog> createState() =>
      _CreatePullRequestDialogState();
}

class _CreatePullRequestDialogState extends State<_CreatePullRequestDialog>
    with _SendsPullRequest {
  late final _title = TextEditingController(text: widget.title);
  final _body = TextEditingController();
  late final _head = TextEditingController(text: widget.head);
  late final _base = TextEditingController(text: _baseOfHead);
  bool _draft = false;

  /// The person wrote the base, so it stays.
  bool _isBaseChosen = false;

  StackedHead? get _stacked => widget.stacked[_head.text.trim()];

  String get _baseOfHead => _stacked?.base ?? widget.base;

  /// Why the base is what it is, for a branch that stands on another one.
  String? get _baseReason => switch (_stacked) {
    (:final parent, :final base?) when base == _base.text.trim() =>
      'The base is $parent, the branch this one stands on.',
    (:final parent, base: null) =>
      'This branch stands on $parent, which is not on the server.',
    _ => null,
  };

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
    return PopScope(
      canPop: !_isSending,
      child: AppDialog(
        title: 'Create PR',
        busy: _isSending,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('create-pr-head'),
              controller: _head,
              readOnly: _isSending,
              onChanged: (_) => setState(() {
                if (!_isBaseChosen) _base.text = _baseOfHead;
                // The title was of the branch proposed.
                if (_title.text == widget.title) _title.clear();
              }),
              style: _fieldStyle(context),
              decoration: appInputDecoration(
                context,
                label: 'Head branch',
                hint: 'Enter the branch with your changes',
              ),
            ),
            const _Gap(),
            TextField(
              key: const Key('create-pr-base'),
              controller: _base,
              readOnly: _isSending,
              style: _fieldStyle(context),
              decoration: appInputDecoration(context, label: 'Base branch'),
              onChanged: (_) => setState(() => _isBaseChosen = true),
            ),
            if (_baseReason case final reason?)
              Padding(
                padding: EdgeInsets.only(top: AppSpacing.of(context).xs),
                child: SizedBox(
                  width: double.infinity,
                  child: Text(
                    reason,
                    style: AppTypography.of(
                      context,
                    ).meta.copyWith(color: AppPalette.of(context).fg2),
                  ),
                ),
              ),
            if (_head.text.trim().isNotEmpty && _base.text.trim().isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${_head.text.trim()} into ${_base.text.trim()}',
                  style: _fieldStyle(context),
                ),
              ),
            if (!widget.isHeadOnServer && _head.text.trim() == widget.head)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${widget.head} is not on GitHub yet. Push it first.',
                  style: _fieldStyle(context).copyWith(
                    color: AppPalette.of(context).accentWarn,
                  ),
                ),
              ),
            const _Gap(),
            TextField(
              key: const Key('create-pr-title'),
              controller: _title,
              readOnly: _isSending,
              style: _fieldStyle(context),
              decoration: appInputDecoration(context, label: 'Title'),
            ),
            const _Gap(),
            TextField(
              key: const Key('create-pr-body'),
              controller: _body,
              readOnly: _isSending,
              style: _fieldStyle(context),
              minLines: 2,
              maxLines: 5,
              decoration: appInputDecoration(context, label: 'Body'),
            ),
            const _Gap(),
            AppCheckRow(
              label: 'Draft',
              value: _draft,
              onChanged: _isSending
                  ? null
                  : (value) => setState(() => _draft = value),
            ),
            if (_error case final error?) AppDialogError(error),
          ],
        ),
        actions: [
          AppButton.secondary(
            onPressed: _isSending ? null : () => Navigator.of(context).pop(),
            label: 'Cancel',
          ),
          AppButton.primary(
            onPressed: _isSending ? null : _submit,
            label: _isSending ? 'Creating…' : 'Create',
          ),
        ],
      ),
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
    final request = CreatePullRequestRequest(
      title: title,
      body: _body.text.trim(),
      head: head,
      base: base,
      draft: _draft,
    );
    unawaited(_send(() => widget.send(request)));
  }
}

class _EditPullRequestDialog extends StatefulWidget {
  const _EditPullRequestDialog({required this.detail, required this.send});

  final PullRequestDetail detail;
  final Future<PullRequestDetail> Function(UpdatePullRequestRequest) send;

  @override
  State<_EditPullRequestDialog> createState() => _EditPullRequestDialogState();
}

class _EditPullRequestDialogState extends State<_EditPullRequestDialog>
    with _SendsPullRequest {
  late final _title = TextEditingController(text: widget.detail.title);
  late final _body = TextEditingController(text: widget.detail.body);
  late final _base = TextEditingController(text: widget.detail.baseRef);

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _base.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isSending,
      child: AppDialog(
        title: 'Edit PR',
        busy: _isSending,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              readOnly: _isSending,
              style: _fieldStyle(context),
              decoration: appInputDecoration(context, label: 'Title'),
            ),
            const _Gap(),
            TextField(
              controller: _body,
              readOnly: _isSending,
              style: _fieldStyle(context),
              minLines: 2,
              maxLines: 5,
              decoration: appInputDecoration(context, label: 'Body'),
            ),
            const _Gap(),
            TextField(
              controller: _base,
              readOnly: _isSending,
              style: _fieldStyle(context),
              decoration: appInputDecoration(context, label: 'Base branch'),
            ),
            if (_error case final error?) AppDialogError(error),
          ],
        ),
        actions: [
          AppButton.secondary(
            onPressed: _isSending ? null : () => Navigator.of(context).pop(),
            label: 'Cancel',
          ),
          AppButton.primary(
            onPressed: _isSending ? null : _submit,
            label: _isSending ? 'Saving…' : 'Save',
          ),
        ],
      ),
    );
  }

  void _submit() {
    final title = _title.text.trim();
    final base = _base.text.trim();
    if (title.isEmpty || base.isEmpty) {
      setState(() => _error = 'Title and base are required.');
      return;
    }
    final request = UpdatePullRequestRequest(
      title: title,
      body: _body.text.trim(),
      base: base,
    );
    unawaited(_send(() => widget.send(request)));
  }
}

class _MergePullRequestDialog extends StatefulWidget {
  const _MergePullRequestDialog({required this.detail, required this.warnings});

  final PullRequestDetail detail;
  final List<String> warnings;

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
      title: 'Merge #${widget.detail.number}',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.detail.title, style: _fieldStyle(context)),
          Text(
            '${widget.detail.headRef} into ${widget.detail.baseRef}',
            style: AppTypography.of(context).bodyStrong.copyWith(
              color: AppPalette.of(context).fg0,
            ),
          ),
          if (widget.warnings.isNotEmpty) ...[
            SizedBox(height: AppSpacing.of(context).xs),
            Text(
              widget.warnings.join(' '),
              style: AppTypography.of(context).bodyStrong.copyWith(
                color: AppPalette.of(context).accentWarn,
              ),
            ),
          ],
          const _Gap(),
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
                sha: widget.detail.headSha,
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
