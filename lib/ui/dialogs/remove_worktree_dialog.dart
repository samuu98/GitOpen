import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class RemoveWorktreeDialog extends ConsumerStatefulWidget {
  const RemoveWorktreeDialog({
    required this.repo,
    required this.worktree,
    super.key,
  });

  final RepoLocation repo;
  final Worktree worktree;

  static Future<void> show(
    BuildContext context, {
    required RepoLocation repo,
    required Worktree worktree,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => RemoveWorktreeDialog(repo: repo, worktree: worktree),
  );

  @override
  ConsumerState<RemoveWorktreeDialog> createState() => _RemoveWorktreeState();
}

class _RemoveWorktreeState extends ConsumerState<RemoveWorktreeDialog> {
  WorktreeDeleteStatus? _status;
  bool _loading = true;
  bool _busy = false;
  bool _deleteBranch = false;
  bool _forceBranch = false;
  String? _error;
  RepositoryTips _tips = const RepositoryTips();

  /// Commits lost with the worktree, and with its branch when it goes too.
  int _lost = 0;

  BranchDeleteRequest _request(
    WorktreeDeleteStatus status, {
    bool force = false,
  }) => _deleteBranch
      ? BranchDeleteRequest(
          status.branch!,
          sha: status.headSha,
          worktree: status,
          removeWorktree: true,
          lostCommits: _lost,
          forceBranch: _forceBranch,
          forceWorktree: force,
        )
      : BranchDeleteRequest.worktree(
          status,
          lostCommits: _lost,
          forceBranch: _forceBranch,
          forceWorktree: force,
        );

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final flow = ref.read(branchDeletionFlowProvider);
      final status = await flow.inspector.inspectWorktree(
        widget.repo,
        widget.worktree.path,
      );
      if (status == null) throw StateError('Worktree no longer exists.');
      _tips = await flow.inspector.readTips(widget.repo);
      _status = status;
      await _count();
    } on Object catch (e) {
      _error = e is StateError ? e.message : e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _count() async {
    final status = _status;
    if (status == null) return;
    _lost = await ref.read(branchDeletionFlowProvider).lostCommits(
      widget.repo,
      _tips,
      [_request(status)],
    );
  }

  Future<void> _toggleBranch() async {
    setState(() {
      _deleteBranch = !_deleteBranch;
      _loading = true;
    });
    try {
      await _count();
    } on Object catch (e) {
      _error = e.toString();
      _status = null;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final status = _status;
    return AppDialog(
      title: 'Remove worktree?',
      subtitle: 'Review the worktree before removing it',
      busy: _loading || _busy,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Path: ${widget.worktree.path}',
            style: TextStyle(color: palette.fg0),
          ),
          const SizedBox(height: 6),
          Text(
            'Branch: ${widget.worktree.branch ?? '(detached)'}',
            style: TextStyle(color: palette.fg2),
          ),
          if (status?.dirty == true) ...[
            const SizedBox(height: 10),
            Text(
              'Uncommitted or untracked changes will be lost if you '
              'force remove this worktree.',
              style: TextStyle(color: palette.accentErr),
            ),
          ],
          if (status?.missing == true) ...[
            const SizedBox(height: 10),
            Text(
              'Its folder is missing: only the record of it is removed.',
              style: TextStyle(color: palette.fg2),
            ),
          ],
          if (status != null && status.ignored.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Ignored files deleted with it: ${shortList(status.ignored)}',
              style: TextStyle(color: palette.accentErr),
            ),
          ],
          if (_lost > 0) ...[
            const SizedBox(height: 10),
            Text(
              '${commitCount(_lost)} only here.',
              style: TextStyle(color: palette.accentErr),
            ),
            for (final remote in _tips.silentServers)
              Text(
                '$remote did not answer, so its branches do not count as '
                'copies.',
                style: TextStyle(color: palette.accentErr, fontSize: 11.5),
              ),
          ],
          if (status != null && _refusal(status) != null) ...[
            const SizedBox(height: 10),
            Text(
              _refusal(status)!,
              style: TextStyle(color: palette.accentErr),
            ),
          ],
          if (status?.branch != null)
            AppInteractiveSurface(
              onTap: _busy || _loading ? null : _toggleBranch,
              selected: _deleteBranch,
              semanticLabel: 'Also delete the branch',
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: (context, visual) => Row(
                children: [
                  Icon(
                    _deleteBranch
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    size: 17,
                    color: visual.foreground,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Also delete the branch',
                    style: TextStyle(color: visual.foreground),
                  ),
                ],
              ),
            ),
          if (_lost > 0)
            AppInteractiveSurface(
              onTap: _busy
                  ? null
                  : () => setState(
                      () => _forceBranch = !_forceBranch,
                    ),
              selected: _forceBranch,
              semanticLabel: 'Delete commits that exist only here',
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: (context, visual) => Row(
                children: [
                  Icon(
                    _forceBranch
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    size: 17,
                    color: visual.foreground,
                  ),
                  const SizedBox(width: 8),
                  // Expanded, not a bare Text: the label runs to the dialog's
                  // edge at this width.
                  Expanded(
                    child: Text(
                      'Delete commits that exist only here',
                      style: TextStyle(color: visual.foreground),
                    ),
                  ),
                ],
              ),
            ),
          if (_error != null)
            Text(_error!, style: TextStyle(color: palette.accentErr)),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: _busy ? null : () => Navigator.pop(context),
          autofocus: true,
        ),
        AppButton.danger(
          label: 'Remove worktree',
          onPressed:
              _busy ||
                  _loading ||
                  status == null ||
                  _refusal(status) != null ||
                  (_lost > 0 && !_forceBranch)
              ? null
              : _remove,
        ),
      ],
    );
  }

  String? _refusal(WorktreeDeleteStatus status) => status.isMain
      ? 'The main worktree cannot be removed.'
      : status.locked
      ? 'This worktree is locked and cannot be removed.'
      : status.hasSubmodules
      ? 'This worktree has submodules, whose contents would be lost.'
      : null;

  Future<void> _remove() async {
    final status = _status!;
    if (_lost > 0) {
      final confirmed = await ConfirmDialog.show(
        context,
        title: _deleteBranch
            ? 'Force delete branch?'
            : 'Remove worktree with its commits?',
        body: '${commitCount(_lost)} only here. $restorePointNote',
        confirmLabel: _deleteBranch ? 'Force delete' : 'Remove',
        dangerous: true,
      );
      if (!confirmed || !mounted) return;
    }
    var force = false;
    if (status.dirty) {
      force = await ConfirmDialog.show(
        context,
        title: 'Force remove dirty worktree?',
        body:
            'Uncommitted changes and untracked files in '
            '"${status.path}" will be lost. $restorePointNote',
        confirmLabel: 'Force remove',
        dangerous: true,
      );
      if (!force || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final run = await ref
        .read(gitActionsControllerProvider)
        .removeWorktreeWithBranch(
          context,
          widget.repo,
          _request(status, force: force),
        );
    if (!mounted) return;
    final result = run.value;
    // A refresh failure is the runner's toast: git did the work, so the dialog
    // closes exactly as it does on success.
    if (result?.error == null &&
        (run.status == ActionRunStatus.succeeded ||
            run.status == ActionRunStatus.refreshFailed)) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = false;
      _loading = true;
      _forceBranch = false;
      _deleteBranch = false;
      _error = result?.error ?? 'Removal could not complete.';
    });
    // What is shown must match what git now sees before another attempt.
    final error = _error;
    await _load();
    if (mounted) setState(() => _error = error);
  }
}
