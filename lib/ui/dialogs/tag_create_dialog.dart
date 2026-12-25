import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/ref_name.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/ref_name_field.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Creates a tag on [at], or on the current commit: annotated when it has a
/// message. It stays open until git has done it.
class TagCreateDialog extends ConsumerStatefulWidget {
  const TagCreateDialog({required this.repo, super.key, this.at});
  final RepoLocation repo;
  final CommitSha? at;

  static Future<void> show(
    BuildContext context,
    RepoLocation repo, {
    CommitSha? at,
  }) => showDialog<void>(
    context: context,
    builder: (_) => TagCreateDialog(repo: repo, at: at),
  );

  @override
  ConsumerState<TagCreateDialog> createState() => _State();
}

class _State extends ConsumerState<TagCreateDialog> {
  final _nameCtl = TextEditingController();
  final _messageCtl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _nameCtl.dispose();
    _messageCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final taken = {
      for (final tag
          in ref.watch(sidebarDataProvider(widget.repo)).value?.tags ??
              const <Tag>[])
        tag.name,
    };
    final name = _nameCtl.text.trim();
    final ready =
        !_busy && name.isNotEmpty && refNameProblem(name, taken: taken) == null;
    final branch = branchAt(
      ref.watch(localBranchesProvider(widget.repo)).value ?? const <Branch>[],
      widget.at,
    );
    return KeepsTyped(
      typed: name.isNotEmpty || _messageCtl.text.isNotEmpty,
      child: AppDialog(
        title: 'Tag here',
        subtitle: switch ((
          (widget.at ?? branch?.tipSha)?.short(),
          branch?.name,
        )) {
          (final at?, final branch?) => 'On $at, the tip of $branch',
          (final at?, null) => 'On $at',
          (null, _) => 'On the current commit',
        },
        width: AppDialog.narrow,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RefNameField(
              controller: _nameCtl,
              label: 'Tag name',
              taken: taken,
              error: _error,
              onChanged: () => setState(() => _error = null),
              onSubmitted: () {
                if (ready) unawaited(_create(name));
              },
            ),
            TextField(
              controller: _messageCtl,
              onChanged: (_) => setState(() {}),
              maxLines: 3,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'Message (optional — creates an annotated tag)',
              ),
            ),
          ],
        ),
        actions: [
          AppButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.pop(context),
          ),
          AppButton.primary(
            label: 'Create tag',
            onPressed: ready ? () => _create(name) : null,
          ),
        ],
      ),
    );
  }

  Future<void> _create(String name) async {
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    final message = _messageCtl.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref
        .read(gitActionsControllerProvider)
        .createTag(
          widget.repo,
          name,
          at: widget.at,
          message: message.isEmpty ? null : message,
          shownByCaller: () => mounted,
        );
    if (!mounted) return;
    if (result.outcome == ActionOutcome.success) return Navigator.pop(context);
    setState(() {
      _busy = false;
      _error = result.message;
    });
  }
}
