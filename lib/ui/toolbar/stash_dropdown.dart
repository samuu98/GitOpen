import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/repo_action.dart';
import 'package:gitopen/ui/working_copy/diff_preview_pane.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';
import 'package:path/path.dart' as p;

Future<String?> promptStashFileMessage(BuildContext context, String title) {
  var message = '';
  return showDialog<String>(
    context: context,
    builder: (context) => AppDialog(
      title: title,
      width: 420,
      content: TextField(
        autofocus: true,
        style: TextStyle(color: AppPalette.of(context).fg0, fontSize: 13),
        decoration: appInputDecoration(context, label: 'Message (optional)'),
        onChanged: (value) => message = value,
        onSubmitted: (value) => Navigator.pop(context, value),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        AppButton.primary(
          label: 'OK',
          onPressed: () => Navigator.pop(context, message),
        ),
      ],
    ),
  );
}

/// The stash actions that are not about one row of the drawer.
/// [selected] is the file selected in Changes, if any.
List<RepoActionEntry> stashActions(
  RepoLocation repo, {
  ({String path, WorkingFileEntry entry})? selected,
}) => [
  AppMenuItem(
    icon: Icons.save_outlined,
    label: 'Stash changes…',
    shortcut: 'stash',
    value: (context, ref) => StashActions(context, ref).stashSave(repo),
  ),
  if (selected case (:final path, :final entry)
      when entry.workingTreeState != WorkingFileState.conflicted &&
          entry.indexState != WorkingFileState.conflicted)
    AppMenuItem(
      icon: Icons.inventory_outlined,
      label: 'Stash selected file (${p.basename(path)})…',
      value: (context, ref) => StashActions(context, ref)._stashSelectedFile(
        repo,
        path,
        includeUntracked: entry.workingTreeState == WorkingFileState.untracked,
      ),
    ),
  AppMenuItem(
    icon: Icons.arrow_downward,
    label: 'Apply latest stash',
    value: (context, ref) => StashActions(
      context,
      ref,
    )._onLatest(repo, ref.read(gitActionsControllerProvider).stashApply),
  ),
  AppMenuItem(
    icon: Icons.eject_outlined,
    label: 'Pop latest stash',
    value: (context, ref) => StashActions(
      context,
      ref,
    )._onLatest(repo, ref.read(gitActionsControllerProvider).stashPop),
  ),
  const AppMenuDivider(),
  AppMenuItem(
    icon: Icons.list_outlined,
    label: 'View stashes',
    value: (context, ref) => StashActions(context, ref).viewStashes(repo),
  ),
];

/// "…" in the header of the stashes.
class StashDropdown extends ConsumerWidget {
  const StashDropdown({required this.repo, super.key});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppIconButton(
    icon: Icons.more_horiz,
    tooltip: 'Stash actions',
    onPressed: () => unawaited(
      showActionMenu(
        context,
        ref,
        stashActions(repo, selected: ref.read(selectedChangeProvider(repo))),
      ),
    ),
  );
}

class StashActions {
  const StashActions(this.context, this.ref);
  final BuildContext context;
  final WidgetRef ref;

  Future<void> _onLatest(
    RepoLocation repo,
    Future<void> Function(BuildContext, RepoLocation, Stash) action,
  ) async {
    final latest = await _latestStash(repo);
    if (latest == null || !context.mounted) return;
    await action(context, repo, latest);
  }

  Future<Stash?> _latestStash(RepoLocation repo) async {
    final stashes = await _stashes(repo);
    if (stashes?.isEmpty ?? false) {
      ref.read(actionFeedbackProvider).showActionFailure('No stashes.');
    }
    return stashes?.firstOrNull;
  }

  /// The stashes, or null after saying why they cannot be read.
  Future<List<Stash>?> _stashes(RepoLocation repo) async {
    final feedback = ref.read(actionFeedbackProvider);
    try {
      return await ref.read(gitReadOperationsProvider).getStashes(repo);
    } on GitReadException catch (error) {
      feedback.showActionFailure('Stash check failed: ${error.message}');
      return null;
    }
  }

  Future<void> stashSave(RepoLocation repo) async {
    final feedback = ref.read(actionFeedbackProvider);
    final RepoStatus status;
    try {
      status = await ref.read(repoStatusProvider(repo).future);
    } on GitReadException catch (error) {
      feedback.showActionFailure('Stash check failed: ${error.message}');
      return;
    }
    if (!context.mounted) return;
    var changed = 0;
    var staged = 0;
    var added = 0;
    for (final entry in status.entries) {
      if (entry.workingTreeState == WorkingFileState.untracked) {
        added += status.untrackedFolders[entry.path]?.length ?? 1;
      } else if (entry.workingTreeState != WorkingFileState.ignored) {
        changed++;
        if (entry.indexState != WorkingFileState.unmodified) staged++;
      }
    }
    var message = '';
    var stagedOnly = false;
    var includeNew = added > 0;

    String files(int count, String kind) =>
        '$count $kind ${count == 1 ? 'file' : 'files'}';
    String summary() {
      final saving = [
        if (stagedOnly)
          files(staged, 'staged')
        else if (changed > 0)
          files(changed, 'changed'),
        if (includeNew) files(added, 'new'),
      ];
      final what = saving.isEmpty
          ? 'Nothing to stash.'
          : 'Set aside ${saving.join(' and ')}.';
      if (added == 0 || includeNew) return what;
      final verb = added == 1 ? 'stays' : 'stay';
      return '$what ${files(added, 'new')} $verb here.';
    }

    void submit(BuildContext ctx) => Navigator.pop(
      ctx,
      (message: message.trim(), stagedOnly: stagedOnly),
    );

    final choice = await showDialog<({String message, bool stagedOnly})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AppDialog(
          title: 'Stash changes',
          width: 420,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                summary(),
                style: AppTypography.of(ctx).body.copyWith(
                  color: AppPalette.of(ctx).fg0,
                ),
              ),
              SizedBox(height: AppSpacing.of(ctx).md),
              TextField(
                autofocus: true,
                onChanged: (value) => message = value,
                onSubmitted: (_) => submit(ctx),
                decoration: appInputDecoration(
                  ctx,
                  label: 'Message (optional)',
                ),
              ),
              if (added > 0)
                CheckboxListTile(
                  title: const Text('Include new files'),
                  value: includeNew,
                  onChanged: (value) => setDialogState(() {
                    includeNew = value ?? false;
                    if (includeNew) stagedOnly = false;
                  }),
                ),
              CheckboxListTile(
                title: const Text('Staged changes only'),
                value: stagedOnly,
                onChanged: staged > 0
                    ? (value) => setDialogState(() {
                        stagedOnly = value ?? false;
                        if (stagedOnly) includeNew = false;
                      })
                    : null,
              ),
            ],
          ),
          actions: [
            AppButton.secondary(
              label: 'Cancel',
              onPressed: () => Navigator.pop(ctx),
            ),
            AppButton.primary(
              label: 'Stash',
              onPressed: () => submit(ctx),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || choice == null) return;
    if (choice.stagedOnly) {
      final service = ref.read(gitActionsServiceProvider);
      final run = await ref
          .read(actionRunnerProvider)
          .runAndRefresh(
            key: 'stash-save',
            repo: repo,
            scopes: const {
              RefreshScope.sidebar,
              RefreshScope.status,
              RefreshScope.workingCopy,
            },
            action: () =>
                service.stashSave(repo, choice.message, stagedOnly: true),
            failed: (result) => result.outcome == ActionOutcome.failed,
          );
      if (run.status == ActionRunStatus.failed) {
        feedback.showActionFailure(run.value?.message ?? 'Stash failed.');
      }
      return;
    }
    await ref
        .read(gitActionsControllerProvider)
        .stashSave(repo, choice.message, includeUntracked: includeNew);
  }

  Future<void> _stashSelectedFile(
    RepoLocation repo,
    String path, {
    required bool includeUntracked,
  }) async {
    final msg = await promptStashFileMessage(context, 'Stash $path');
    if (msg == null || !context.mounted) return;
    await ref
        .read(gitActionsControllerProvider)
        .stashSave(
          repo,
          msg.trim(),
          includeUntracked: includeUntracked,
          paths: [path],
        );
    if (context.mounted) ref.invalidate(repoStatusProvider(repo));
  }

  Future<void> viewStashes(RepoLocation repo, {Stash? selected}) async {
    final stashes = await _stashes(repo);
    if (stashes == null || !context.mounted || !isOnScreen(context, repo)) {
      return;
    }
    var index = 0;
    if (selected != null) {
      index = stashes.indexOf(selected);
      if (index < 0) {
        // A new stash moves the others. Never select a different commit at
        // the old position, or guess between duplicate entries.
        index = stashes.indexWhere((s) => s.sha == selected.sha);
        if (index < 0 ||
            stashes.lastIndexWhere((s) => s.sha == selected.sha) != index) {
          ref
              .read(actionFeedbackProvider)
              .showActionFailure(
                'The stash list changed. Reload the stashes and try again.',
              );
          return;
        }
      }
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _StashListDialog(
        repo: repo,
        initialStashes: stashes,
        initialSelection: index,
      ),
    );
  }
}

final _stashDiffProvider = FutureProvider.family
    .autoDispose<DiffResult, ({RepoLocation repo, CommitSha sha})>(
      (ref, key) =>
          ref.watch(gitReadOperationsProvider).getStashDiff(key.repo, key.sha),
    );

class _StashListDialog extends ConsumerStatefulWidget {
  const _StashListDialog({
    required this.repo,
    required this.initialStashes,
    required this.initialSelection,
  });

  final RepoLocation repo;
  final List<Stash> initialStashes;
  final int initialSelection;

  @override
  ConsumerState<_StashListDialog> createState() => _StashListDialogState();
}

class _StashListDialogState extends ConsumerState<_StashListDialog> {
  late List<Stash> _stashes = List.of(widget.initialStashes);
  late int _selected = widget.initialSelection;

  /// Why the stashes could not be read again.
  String? _error;
  String? _restoreError;
  bool _conflict = false;

  Stash? get _selectedStash {
    if (_stashes.isEmpty) return null;
    final index = _selected.clamp(0, _stashes.length - 1);
    return _stashes[index];
  }

  Future<void> _refreshStashes() async {
    var stashes = const <Stash>[];
    String? error;
    try {
      stashes = await ref
          .read(gitReadOperationsProvider)
          .getStashes(widget.repo);
    } on GitReadException catch (failure) {
      error = failure.message;
    }
    if (!mounted) return;
    setState(() {
      _error = error;
      _stashes = stashes;
      if (_stashes.isEmpty) {
        _selected = 0;
      } else if (_selected >= _stashes.length) {
        _selected = _stashes.length - 1;
      }
    });
  }

  Future<void> _apply() async {
    final stash = _selectedStash;
    if (stash == null || !closeUnlessOnScreen(context, widget.repo)) return;
    final result = await ref
        .read(gitActionsControllerProvider)
        .stashApply(context, widget.repo, stash);
    if (!mounted || !isOnScreen(context, widget.repo)) return;
    final conflict = result.outcome == ActionOutcome.conflict ||
        (result.outcome == ActionOutcome.failed &&
            (ref.read(repoStatusProvider(widget.repo)).value?.hasConflicts ??
                false));
    if (!conflict && _selectedStash != stash) return;
    setState(() {
      _conflict = conflict;
      _restoreError = conflict
          ? 'Applying the stash left files in conflict.'
          : result.message;
    });
  }

  void _solve() {
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    ref.read(branchDrawerRequestProvider.notifier).state = false;
    showView(ref, MainView.changes);
    Navigator.pop(context);
  }

  Future<void> _pop() async {
    final stash = _selectedStash;
    if (stash == null || !closeUnlessOnScreen(context, widget.repo)) return;
    final result = await ref
        .read(gitActionsControllerProvider)
        .stashPop(context, widget.repo, stash);
    if (!mounted) return;
    setState(() => _restoreError = result.message);
    await _refreshStashes();
  }

  Future<void> _drop() async {
    final stash = _selectedStash;
    if (stash == null) return;
    final confirmed = await ConfirmDialog.show(
      context,
      title: 'Drop stash?',
      body:
          '"stash@{${stash.index}}: ${stash.message}" will be dropped. '
          '$restorePointNote',
      confirmLabel: 'Drop',
      hold: true,
    );
    if (!confirmed || !mounted) return;
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    await ref.read(gitActionsControllerProvider).stashDrop(widget.repo, stash);
    await _refreshStashes();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final stash = _selectedStash;
    final busy = ref.watch(busyProvider);
    final pending =
        stash != null &&
        (busy.isRunning(
              '${widget.repo.id.value}/stash-restore:${stash.index}',
            ) ||
            busy.isRunning(
              '${widget.repo.id.value}/stash-drop:${stash.index}',
            ));
    return AppDialog(
      title: 'Stashes',
      width: 820,
      busy: pending,
      contentPadding: const EdgeInsets.all(12),
      content: _error != null
          ? SizedBox(
              height: 220,
              child: AppErrorState(
                message: 'Could not read the stashes',
                detail: _error,
                onRetry: _refreshStashes,
              ),
            )
          : _stashes.isEmpty
          ? SizedBox(
              height: 220,
              child: Center(
                child: Text(
                  'No stashes.',
                  style: TextStyle(color: palette.fg2, fontSize: 12.5),
                ),
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_restoreError case final error?) AppDialogError(error),
                SizedBox(
                  height: 430,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 240,
                        child: _StashList(
                          stashes: _stashes,
                          selected: _selected,
                          onSelected: (i) => setState(() {
                            if (!_conflict) _restoreError = null;
                            _selected = i;
                          }),
                        ),
                      ),
                      VerticalDivider(width: 17, color: palette.border),
                      Expanded(
                        child: stash == null
                            ? const SizedBox.shrink()
                            : _StashDiffPreview(
                                repo: widget.repo,
                                stash: stash,
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
      actions: [
        Row(
          children: [
            if (!_conflict)
              AppButton.danger(
                label: 'Drop',
                quiet: true,
                icon: Icons.delete_outline,
                onPressed: stash == null || pending ? null : _drop,
              ),
            const Spacer(),
            AppButton.secondary(
              label: 'Close',
              onPressed: () => Navigator.pop(context),
            ),
            SizedBox(width: AppSpacing.of(context).sm),
            if (_conflict)
              AppButton.primary(label: 'Solve conflicts', onPressed: _solve)
            else ...[
              AppButton.secondary(
                label: 'Pop',
                icon: Icons.eject_outlined,
                onPressed: stash == null || pending ? null : _pop,
              ),
              SizedBox(width: AppSpacing.of(context).sm),
              AppButton.primary(
                label: 'Apply',
                icon: Icons.file_download_outlined,
                onPressed: stash == null || pending ? null : _apply,
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _StashList extends StatelessWidget {
  const _StashList({
    required this.stashes,
    required this.selected,
    required this.onSelected,
  });

  final List<Stash> stashes;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return ListView.builder(
      itemCount: stashes.length,
      itemBuilder: (context, i) {
        final stash = stashes[i];
        final isSelected = i == selected;
        return Material(
          color: isSelected ? palette.bgAccent : Colors.transparent,
          child: InkWell(
            onTap: () => onSelected(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Tooltip(
                message: stash.displayName,
                child: Text(
                  stash.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: palette.fg0),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StashDiffPreview extends ConsumerWidget {
  const _StashDiffPreview({required this.repo, required this.stash});

  final RepoLocation repo;
  final Stash stash;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final async = ref.watch(
      _stashDiffProvider((repo: repo, sha: stash.sha)),
    );
    return ColoredBox(
      color: palette.bg1,
      child: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Text(
            'Could not read the stash. ${errorSentence(e)}',
            style: TextStyle(color: palette.accentErr, fontSize: 12),
          ),
        ),
        data: (diff) {
          if (diff.files.isEmpty) {
            return Center(
              child: Text(
                'No patch in this stash.',
                style: TextStyle(color: palette.fg2, fontSize: 12),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(8),
            children: [
              for (final file in diff.files) ...[
                DiffHeader(path: file.path, fileDiff: file),
                if (file.isBinary)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Binary file',
                      style: TextStyle(color: palette.fg2, fontSize: 12),
                    ),
                  )
                else
                  for (final hunk in file.hunks)
                    HunkBlock(
                      hunk: hunk,
                      language: languageForPath(file.path),
                    ),
              ],
            ],
          );
        },
      ),
    );
  }
}
