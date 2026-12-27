import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/branch_deletion.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_check_row.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Keeps confirmation, progress and per-branch failures in the same modal. When
/// all went well it closes, and the notice of the action says it.
class DeleteBranchesDialog extends ConsumerStatefulWidget {
  const DeleteBranchesDialog({
    required this.repo,
    required this.branches,
    required this.allBranches,
    super.key,
  });

  final RepoLocation repo;
  final List<Branch> branches;
  final List<Branch> allBranches;

  static Future<void> show(
    BuildContext context, {
    required RepoLocation repo,
    required List<Branch> branches,
    required List<Branch> allBranches,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => DeleteBranchesDialog(
      repo: repo,
      branches: branches,
      allBranches: allBranches,
    ),
  );

  @override
  ConsumerState<DeleteBranchesDialog> createState() => _DeleteBranchesState();
}

class _DeleteEntry {
  _DeleteEntry(
    this.name, {
    required this.remote,
    required this.current,
    this.picked = false,
  });

  final String name;
  final bool remote;
  final bool current;

  /// The user asked for this one, not for its other side.
  final bool picked;
  bool selected = false;
  bool removeWorktree = false;

  /// Set when the last run left it alone and it can be tried again: it would
  /// lose commits, or something was no longer as shown.
  bool retry = false;
  BranchDeleteStatus? status;
  ServerBranchStatus? server;
  String? inspectError;

  /// All its commits are in the main branch.
  bool merged = false;

  /// The other branches with all its commits.
  List<BranchHolder> holders = const [];

  /// The commits only the listed branches hold; null until read.
  Set<String>? only;

  /// How many of them go with it, given what else is selected.
  int? lost;

  String? get sha => remote ? server?.sha : status?.sha;
  WorktreeDeleteStatus? get worktree => status?.worktree;
}

class _DeleteBranchesState extends ConsumerState<DeleteBranchesDialog> {
  late List<_DeleteEntry> _entries = _makeEntries(const []);
  bool _loading = true;
  bool _busy = false;
  bool _forceBranch = false;
  int _done = 0;
  int _total = 0;

  /// How each branch of the runs so far ended, by its name.
  Map<String, BranchDeleteResult>? _results;
  String? _error;
  RepositoryTips _tips = const RepositoryTips();
  MainBranch? _main;

  List<_DeleteEntry> _makeEntries(List<String> remotes) {
    final entries = <String, _DeleteEntry>{};
    for (final branch in widget.branches) {
      final targets = branchDeletionTargets(
        branch,
        widget.allBranches,
        remotes,
      );
      if (targets.localName case final name?) {
        entries.putIfAbsent(
          'local:$name',
          () => _DeleteEntry(
            name,
            remote: false,
            current: targets.localIsCurrent,
            // Picking only the server side must not take the local one along.
            picked: widget.branches.any(
              (b) => !b.isRemote && b.name == name,
            ),
          ),
        );
      }
      if (targets.remoteRef case final name?) {
        entries.putIfAbsent(
          'remote:$name',
          // A server-side delete reaches everyone, so it is always opt-in.
          () => _DeleteEntry(name, remote: true, current: false),
        );
      }
    }
    return entries.values.toList();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final flow = ref.read(branchDeletionFlowProvider);
    // After a run the rows keep what happened to them.
    final first = _results == null;
    try {
      if (first) {
        final remotes = await flow.inspector.remotes(widget.repo);
        if (!mounted) return;
        setState(() => _entries = _makeEntries(remotes));
      }
      _tips = await flow.inspector.readTips(widget.repo);
      _main = await flow.inspector.mainBranch(widget.repo);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _error = errorSentence(e);
          for (final entry in _entries) {
            entry
              ..inspectError = 'Not checked'
              ..selected = false;
          }
          _loading = false;
        });
      }
      return;
    }
    for (final entry in _entries) {
      if (!mounted) return;
      entry.inspectError = null;
      try {
        if (entry.remote) {
          entry.server = await flow.inspector.inspectServer(
            widget.repo,
            entry.name,
            _tips,
          );
        } else {
          entry.status = await flow.inspector.inspect(widget.repo, entry.name);
        }
      } on Object catch (e) {
        entry.inspectError = errorSentence(e);
      }
      if (mounted) setState(() {});
    }
    final listed = [
      for (final e in _entries)
        if (e.sha != null) _request(e),
    ];
    for (final entry in _entries.where((e) => e.sha != null)) {
      if (!mounted) return;
      await _readCommits(flow, listed, entry);
    }
    if (!mounted) return;
    setState(() {
      for (final entry in _entries) {
        if (first) {
          // One in a worktree can only go with it, which is asked for apart.
          entry.selected =
              entry.picked &&
              (widget.branches.length == 1 ||
                  entry.merged && entry.worktree == null);
        }
        if (_blocked(entry)) entry.selected = false;
      }
      _count();
      // Merged as far as was fetched, but its server did not confirm it.
      if (first && widget.branches.length > 1) {
        for (final entry in _entries.where(_losesCommits)) {
          entry.selected = false;
        }
        _count();
      }
      _loading = false;
    });
  }

  /// Reads where the commits of [entry] are, once for any choice of rows.
  Future<void> _readCommits(
    BranchDeletionFlow flow,
    List<BranchDeleteRequest> listed,
    _DeleteEntry entry,
  ) async {
    final (repo, main, own) = (widget.repo, _main, _request(entry));
    try {
      entry
        ..only = await flow.commitsOnlyIn(repo, _tips, listed, own)
        ..merged =
            main != null &&
            !_isMain(entry) &&
            await flow.isMerged(repo, main, own);
      if (!entry.merged) {
        entry.holders = await flow.holders(repo, _tips, own);
      }
    } on Object catch (e) {
      entry.inspectError = errorSentence(e);
    }
  }

  bool _isMain(_DeleteEntry e) =>
      e.name == (e.remote ? _main?.serverName : _main?.name);

  BranchDeleteRequest _request(_DeleteEntry e, {bool forceWorktree = false}) =>
      BranchDeleteRequest(
        e.name,
        sha: e.sha,
        remote: e.remote,
        worktree: e.worktree,
        lostCommits: e.lost ?? 0,
        forceBranch: _forceBranch,
        removeWorktree: e.removeWorktree,
        forceWorktree: forceWorktree && e.worktree?.dirty == true,
      );

  /// Counts what each row would lose together with the selected ones.
  void _count() {
    final kept = _entries.where((e) => !e.selected).toList();
    for (final entry in _entries) {
      entry.lost = entry.only
          ?.where(
            (commit) => !kept.any(
              (e) => e != entry && (e.only?.contains(commit) ?? false),
            ),
          )
          .length;
    }
  }

  void _toggle(void Function() change) => setState(() {
    change();
    _count();
  });

  /// True once a run left a branch that can be tried again: the dialog stays
  /// interactive for exactly that instead of ending on a dead result list.
  bool get _canRetry => _entries.any((e) => e.retry);

  /// Rows and checkboxes are frozen while a run is in flight and after a final
  /// result — but not when a refused branch can still be deleted.
  bool get _locked => _busy || (_results != null && !_canRetry);

  /// After a result only a refused branch can be picked again: every other
  /// row is already deleted or reported.
  bool _frozen(_DeleteEntry e) => _busy || (_results != null && !e.retry);

  bool _blocked(_DeleteEntry e) =>
      e.current ||
      e.inspectError != null ||
      e.status?.exists == false ||
      e.server?.exists == false ||
      e.status?.inUse != null ||
      e.worktree?.isMain == true ||
      e.worktree?.locked == true ||
      e.worktree?.hasSubmodules == true;

  /// A selected row that would only fail as configured does not count.
  bool _ready(_DeleteEntry e) {
    final lost = e.lost;
    if (e.sha == null || lost == null) return false;
    return (lost == 0 || _forceBranch) &&
        (e.worktree == null || e.removeWorktree);
  }

  bool _losesCommits(_DeleteEntry e) => (e.lost ?? 0) > 0;

  String _status(_DeleteEntry e) {
    if (e.inspectError != null) return e.inspectError!;
    if (e.current) return 'Current branch — skipped';
    final worktree = e.worktree;
    if (worktree?.isMain == true) {
      return 'Checked out in the main worktree — skipped';
    }
    if (worktree?.locked == true) return 'Locked worktree — skipped';
    if (worktree?.hasSubmodules == true) {
      return 'Worktree with submodules — skipped';
    }
    if (e.status?.inUse case final use?) return '$use — skipped';
    if (e.server?.exists == false) return 'Already deleted on the server';
    if (e.status?.exists == false) return 'Branch no longer exists';
    final lost = e.lost;
    if (lost == null) return 'Checking branch…';
    return [
      if (e.remote) 'Remote branch on the server',
      if (e.server?.verified == false) 'The server did not answer',
      _whereItsCommitsAre(e, lost),
      if (worktree != null) 'Checked out in ${worktree.path}',
      if (worktree?.missing == true) 'Its folder is missing',
      if (worktree?.dirty == true)
        'Uncommitted or untracked changes will be lost if removed',
      if (worktree != null && worktree.ignored.isNotEmpty)
        'Ignored files deleted with it: ${shortList(worktree.ignored)}',
    ].join('. ');
  }

  String _whereItsCommitsAre(_DeleteEntry e, int lost) {
    if (lost > 0) {
      return 'Only here: $lost ${lost == 1 ? 'commit' : 'commits'} would go';
    }
    if (e.merged) return 'Merged into ${_main!.name}';
    final holder = e.holders
        .where(
          (h) => !_entries.any(
            (o) => o.selected && o.name == h.name && o.remote == h.remote,
          ),
        )
        .firstOrNull;
    final where = switch (holder) {
      null => 'other branches or tags have its commits',
      (:final name, remote: true) => 'the server has its commits ($name)',
      (:final name, remote: false) => '$name has its commits',
    };
    if (_isMain(e)) return 'Default branch; $where';
    final main = _main;
    if (main == null) return 'No default branch found; $where';
    return 'Not merged into ${main.name}; $where';
  }

  /// `branch`, or how many of the rows are ticked.
  String get _what {
    if (widget.branches.length == 1) return 'branch';
    // Nothing is ticked before it is known what is merged.
    if (_loading && _results == null) return 'branches';
    final ticked = _entries.where((e) => e.selected).length;
    final all = _entries.length;
    return ticked == all ? '$all branches' : '$ticked of $all branches';
  }

  String get _title {
    if (_busy) return _total == 1 ? 'Deleting branch' : 'Deleting branches';
    final results = _results;
    if (results == null) return 'Delete $_what?';
    final deleted = results.values.where((r) => r.error == null).length;
    if (results.length == 1) return 'Branch not deleted';
    return deleted == 0
        ? 'No branch was deleted'
        : 'Deleted $deleted of ${results.length} branches';
  }

  String? get _subtitle => _busy
      ? 'Deleting $_done of $_total…'
      : _results == null || _canRetry
      ? 'Review each branch before deleting'
      : null;

  /// What a run that left something did, one paragraph for each reason.
  List<Widget> _told(
    Iterable<BranchDeleteResult> results,
    AppTypography typography,
    AppPalette palette,
  ) {
    final deleted = [
      for (final result in results)
        if (result.error == null) result.name,
    ];
    final left = <String, List<String>>{};
    for (final BranchDeleteResult(:name, :error, :worktreeRemoved) in results) {
      if (error == null) continue;
      left
          .putIfAbsent(
            '${worktreeRemoved ? 'Worktree removed. ' : ''}$error',
            () => [],
          )
          .add(name);
    }
    return [
      if (deleted.isNotEmpty)
        Text(
          'Deleted: ${shortList(deleted)}',
          style: typography.body.copyWith(color: palette.fg0),
        ),
      for (final MapEntry(key: reason, value: names) in left.entries)
        AppDialogError('Not deleted: ${shortList(names)}. $reason'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final results = _results;
    final dialog = AppDialog(
      title: _title,
      subtitle: _subtitle,
      width: AppDialog.wide,
      busy: _busy || _loading,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (results != null) ...[
            ..._told(results.values, typography, palette),
            if (_canRetry) SizedBox(height: spacing.md),
          ],
          // Then only those that can be tried again.
          for (final entry in _entries.where(
            (e) => results == null || e.retry,
          )) ...[
            AppCheckRow(
              label: entry.name,
              detail: _status(entry),
              value: entry.selected,
              semanticLabel: 'Delete ${entry.name}',
              onChanged: _frozen(entry) || _blocked(entry)
                  ? null
                  : (v) => _toggle(() => entry.selected = v),
            ),
            if (entry.selected && entry.worktree != null && !_blocked(entry))
              AppCheckRow(
                label: 'Also remove the worktree',
                value: entry.removeWorktree,
                semanticLabel: 'Also remove the worktree for ${entry.name}',
                indented: true,
                onChanged: _frozen(entry)
                    ? null
                    : (v) => _toggle(() => entry.removeWorktree = v),
              ),
          ],
          for (final remote in _tips.silentServers)
            Text(
              '$remote did not answer, so its branches do not count as copies.',
              style: typography.meta.copyWith(color: palette.accentErr),
            ),
          if (_entries.any(_losesCommits))
            AppCheckRow(
              label: 'Delete commits that exist only here',
              value: _forceBranch,
              onChanged: _locked
                  ? null
                  : (v) => setState(() => _forceBranch = v),
            ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        AppButton.secondary(
          // The run took the focus away: this one starts with it again.
          key: ValueKey(_busy),
          label: _results == null ? 'Cancel' : 'Close',
          onPressed: _busy ? null : () => Navigator.pop(context),
          autofocus: true,
        ),
        // A refused branch keeps the action available: the force option above
        // is only an offer if the user can act on it.
        if (_results == null || _canRetry)
          AppButton.danger(
            label: widget.branches.length == 1 ? 'Delete' : 'Delete $_what',
            onPressed:
                _busy ||
                    _loading ||
                    !_entries.any((e) => e.selected && _ready(e))
                ? null
                : _run,
          ),
      ],
    );
    return CallbackShortcuts(
      bindings: {
        if (!_busy)
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(context),
      },
      child: dialog,
    );
  }

  Future<void> _run() async {
    final selected = _entries.where((e) => e.selected).toList();
    if (_forceBranch && selected.any(_losesCommits)) {
      final int lost;
      try {
        lost = await ref
            .read(branchDeletionFlowProvider)
            .lostCommits(widget.repo, _tips, selected.map(_request));
      } on Object catch (e) {
        if (mounted) setState(() => _error = errorSentence(e));
        return;
      }
      if (!mounted) return;
      final names = selected.where(_losesCommits).map((e) => e.name).join(', ');
      final confirmed = await ConfirmDialog.show(
        context,
        title: selected.length == 1
            ? 'Force delete branch?'
            : 'Force delete branches?',
        body: '${commitCount(lost)} only on $names. $restorePointNote',
        confirmLabel: 'Force delete',
        hold: true,
      );
      if (!confirmed || !mounted) return;
    }
    final dirty = selected
        .where((e) => e.removeWorktree && e.worktree?.dirty == true)
        .toList();
    var forceWorktree = false;
    if (dirty.isNotEmpty) {
      final paths = dirty
          .map((e) => '${e.name}: ${e.worktree!.path}')
          .join('\n');
      forceWorktree = await ConfirmDialog.show(
        context,
        title: 'Force remove dirty worktree?',
        body:
            'Uncommitted changes and untracked files will be lost in:\n'
            '$paths\n$restorePointNote',
        confirmLabel: 'Force remove',
        dangerous: true,
      );
      if (!forceWorktree || !mounted) {
        return;
      }
    }
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    setState(() {
      _busy = true;
      _done = 0;
      _total = selected.length;
      _error = null;
    });
    final requests = [
      for (final entry in selected)
        _request(entry, forceWorktree: forceWorktree),
    ];
    final run = await ref
        .read(gitActionsControllerProvider)
        .deleteBranches(
          context,
          widget.repo,
          requests,
          onProgress: (done, total) {
            if (mounted) {
              setState(() {
                _done = done;
                _total = total;
              });
            }
          },
        );
    if (!mounted) {
      return;
    }
    final results = run.value ?? const <BranchDeleteResult>[];
    final all = {...?_results, for (final r in results) r.name: r};
    // What the runs did is in their notices, with the Undo.
    if (all.isNotEmpty && all.values.every((r) => r.error == null)) {
      return Navigator.pop(context);
    }
    for (final entry in _entries) {
      final result = results.where((r) => r.name == entry.name).firstOrNull;
      if (result == null) continue;
      // Only what was left alone stays selected: the retry is not a second
      // attempt at everything.
      entry
        ..retry = result.needsForce || result.changed
        ..selected = entry.retry;
    }
    setState(() {
      _busy = false;
      if (all.isNotEmpty) _results = all;
      // A refresh failure is the runner's toast, not a second message here.
      if (run.status == ActionRunStatus.skipped) {
        _error = 'A deletion is already running.';
      }
      // What the refused rows say must match what git now sees.
      if (_canRetry) _loading = true;
    });
    if (_canRetry) unawaited(_load());
  }
}
