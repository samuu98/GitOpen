import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/ref_name.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/ref_name_field.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Creates a linked worktree: a destination folder plus either a new branch
/// (created there) or an existing ref to check out.
class AddWorktreeDialog extends ConsumerStatefulWidget {
  const AddWorktreeDialog({required this.repo, super.key});
  final RepoLocation repo;

  /// Returns true when a worktree was created.
  static Future<bool> show(BuildContext context, RepoLocation repo) async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => AddWorktreeDialog(repo: repo),
    );
    return created ?? false;
  }

  @override
  ConsumerState<AddWorktreeDialog> createState() => _State();
}

class _State extends ConsumerState<AddWorktreeDialog> {
  final _pathCtl = TextEditingController();
  final _branchCtl = TextEditingController();
  final _refCtl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pathCtl.dispose();
    _branchCtl.dispose();
    _refCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final taken = {
      for (final branch
          in ref.watch(localBranchesProvider(widget.repo)).value ??
              const <Branch>[])
        branch.name,
    };
    final ready =
        !_busy && refNameProblem(_branchCtl.text.trim(), taken: taken) == null;
    return PopScope(
      canPop: !_busy,
      child: AppDialog(
        title: 'Add worktree',
        subtitle: 'Check out a second branch in its own folder',
        busy: _busy,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _pathCtl,
                    autofocus: true,
                    style: typography.body.copyWith(color: palette.fg0),
                    decoration: appInputDecoration(
                      context,
                      label: 'Destination folder',
                    ),
                  ),
                ),
                SizedBox(width: spacing.xs),
                AppIconButton(
                  icon: Icons.folder_open,
                  tooltip: 'Browse…',
                  onPressed: _busy ? null : _pickDest,
                ),
              ],
            ),
            SizedBox(height: spacing.md),
            RefNameField(
              controller: _branchCtl,
              label: 'New branch (created in the worktree)',
              taken: taken,
              autofocus: false,
              onChanged: () => setState(() => _error = null),
              onSubmitted: () {
                if (ready) unawaited(_create());
              },
            ),
            SizedBox(height: spacing.md),
            TextField(
              controller: _refCtl,
              style: typography.body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'Or existing ref to check out (used when no new branch)',
              ),
            ),
            if (_error case final error?) AppDialogError(error),
          ],
        ),
        actions: [
          AppButton.secondary(
            label: 'Cancel',
            onPressed: _busy ? null : () => Navigator.pop(context, false),
          ),
          AppButton.primary(
            label: _error == null ? 'Create' : 'Retry',
            onPressed: ready ? _create : null,
          ),
        ],
      ),
    );
  }

  Future<void> _pickDest() async {
    final dir = await ref
        .read(folderPickerProvider)
        .pickFolder('Worktree folder');
    if (dir != null && mounted) _pathCtl.text = dir;
  }

  Future<void> _create() async {
    if (_busy) return;
    final path = _pathCtl.text.trim();
    if (path.isEmpty) return;
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final newBranch = _branchCtl.text.trim();
    final existingRef = _refCtl.text.trim();
    final run = await ref
        .read(actionRunnerProvider)
        .runAndRefresh<GitResult<void>>(
          key: 'add-worktree:$path',
          repo: widget.repo,
          scopes: const {RefreshScope.sidebar},
          label: 'Adding worktree…',
          action: () => ref
              .read(gitWriteOperationsProvider)
              .addWorktree(
                widget.repo,
                path,
                newBranch: newBranch.isEmpty ? null : newBranch,
                ref: existingRef.isEmpty ? null : existingRef,
              ),
          failed: (result) => result is GitFailure<void>,
        );
    if (!mounted) return;
    switch (run.status) {
      // The worktree exists either way; a failed reload is the runner's toast
      // with its own Retry, not a second message inside a dialog that stays up.
      case ActionRunStatus.succeeded || ActionRunStatus.refreshFailed:
        Navigator.pop(context, true);
      case ActionRunStatus.failed:
        final result = run.value;
        setState(() {
          _busy = false;
          _error = result is GitFailure<void>
              ? result.message
              : 'Could not add worktree';
        });
      case ActionRunStatus.skipped || ActionRunStatus.stale:
        setState(() => _busy = false);
    }
  }
}
