import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/app_select.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/published_warning.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A row in the editable rebase plan: a commit plus the chosen action.
/// The list is held NEWEST-FIRST in the dialog (matching the graph) and only
/// reversed to git's oldest-first todo order when the rebase is launched.
class _PlanRow {
  _PlanRow(this.commit, this.action);
  final CommitInfo commit;
  RebaseTodoAction action;

  /// Lazily created when the action first becomes reword/squash; kept
  /// afterwards so switching away and back preserves the draft.
  TextEditingController? messageController;
  String? originalMessage;

  /// Whether the user wrote the text in [messageController], as opposed to
  /// the original message it was filled with.
  bool typed = false;
  bool loadingMessage = false;
  bool messageUnavailable = false;

  bool get blocksReword =>
      action == RebaseTodoAction.reword &&
      (loadingMessage || messageUnavailable);

  bool get wantsMessage =>
      action == RebaseTodoAction.reword || action == RebaseTodoAction.squash;
}

/// The plan the user confirmed, in git's todo order (oldest-first), and the
/// commits it was made on.
typedef ConfirmedRebase = ({RebaseStart start, List<RebaseTodoEntry> entries});

/// Lets the user reorder (drag or arrows), reword, squash, fixup or drop the
/// commits on top of a base commit. Pure plan-builder: it returns the todo
/// entries and the caller runs the rebase through the git-actions controller.
///
/// [onto] is the base commit the plan is replayed onto (the commit the user
/// right-clicked). The plan is every commit in `onto..HEAD`.
class InteractiveRebaseDialog extends ConsumerStatefulWidget {
  const InteractiveRebaseDialog({
    required this.repo,
    required this.onto,
    super.key,
  });
  final RepoLocation repo;
  final CommitSha onto;

  /// Shows the dialog. Returns the confirmed plan, or `null` if the user
  /// cancelled (or there was nothing to rebase).
  static Future<ConfirmedRebase?> show(
    BuildContext context, {
    required RepoLocation repo,
    required CommitSha onto,
  }) {
    return showDialog<ConfirmedRebase>(
      context: context,
      builder: (_) => InteractiveRebaseDialog(repo: repo, onto: onto),
    );
  }

  @override
  ConsumerState<InteractiveRebaseDialog> createState() =>
      _InteractiveRebaseDialogState();
}

class _InteractiveRebaseDialogState
    extends ConsumerState<InteractiveRebaseDialog> {
  static const double _planHeight = 360;

  late final Future<List<CommitInfo>> _commitsFuture;
  List<_PlanRow>? _plan;
  late RebaseStart _start;
  ({String upstream, int commits})? _published;

  /// The first line of the message of the commit it all goes on top of.
  String? _ontoSummary;

  @override
  void initState() {
    super.initState();
    _commitsFuture = _loadCommits();
  }

  @override
  void dispose() {
    for (final row in _plan ?? const <_PlanRow>[]) {
      row.messageController?.dispose();
    }
    super.dispose();
  }

  /// Commits in `onto..HEAD`, newest-first (git's default log order).
  Future<List<CommitInfo>> _loadCommits() async {
    final git = ref.read(gitReadOperationsProvider);
    final history = await git.getHistory(widget.repo);
    final commits = await git
        .getCommits(
          widget.repo,
          CommitQuery(
            refSpec: '${widget.onto.value}..${history.head.value}',
          ),
        )
        .toList();
    final published = await git.countPublished(
      widget.repo,
      widget.onto,
      history,
    );
    final onto = await git
        .getCommits(
          widget.repo,
          CommitQuery(refSpec: widget.onto.value, take: 1),
        )
        .toList();
    if (!mounted) return commits;
    setState(() {
      _ontoSummary = onto.firstOrNull?.summary;
      _published = published;
      _start = RebaseStart(
        history: history,
        onto: widget.onto,
        commits: [for (final c in commits.reversed) c.sha],
      );
      _plan = [for (final c in commits) _PlanRow(c, RebaseTodoAction.pick)];
    });
    return commits;
  }

  void _move(int index, int delta) {
    final plan = _plan;
    if (plan == null) return;
    final target = index + delta;
    if (target < 0 || target >= plan.length) return;
    setState(() {
      final row = plan.removeAt(index);
      plan.insert(target, row);
    });
  }

  /// Reword prefills with the commit's full message (fetched once);
  /// squash starts empty (= keep git's combined message).
  Future<void> _onActionChanged(_PlanRow row, RebaseTodoAction action) async {
    setState(() {
      row.action = action;
      if (!row.typed) row.messageController?.clear();
    });
    if (!row.wantsMessage) return;
    row.messageController ??= TextEditingController();
    if (action != RebaseTodoAction.reword || row.loadingMessage) return;
    if (row.originalMessage case final original?) {
      if (!row.typed) row.messageController!.text = original;
      return;
    }
    setState(() {
      row
        ..loadingMessage = true
        ..messageUnavailable = false;
    });
    String? original;
    try {
      original = await ref
          .read(gitReadOperationsProvider)
          .getCommitFullMessage(widget.repo, row.commit.sha);
    } on GitReadException {
      // The validation below uses the same message for an unreadable commit.
    }
    if (!mounted) return;
    setState(() {
      row
        ..originalMessage = original
        ..loadingMessage = false
        ..messageUnavailable = original == null;
      if (row.action == RebaseTodoAction.reword &&
          !row.typed &&
          original != null) {
        row.messageController!.text = original;
      }
    });
  }

  String? _validationError(List<_PlanRow> plan) {
    if (plan.any((row) => row.blocksReword && row.messageUnavailable)) {
      return 'Could not read the original commit message as UTF-8.';
    }
    if (plan.any((row) => row.blocksReword && row.loadingMessage)) {
      return 'Loading the original commit message…';
    }
    if (plan.any((row) => row.commit.parentShas.length > 1)) {
      return 'These commits include a merge, which this rebase cannot replay.';
    }
    return validateRebasePlan(_entries());
  }

  /// Oldest-first entries as currently configured (dialog list is
  /// newest-first). A message the user did not type means `null` — keep git's
  /// proposal.
  List<RebaseTodoEntry> _entries() => [
    for (final row in _plan!.reversed)
      RebaseTodoEntry(
        row.commit.sha,
        row.action,
        message: row.wantsMessage && row.typed
            ? row.messageController!.text.trim()
            : null,
      ),
  ];

  void _confirm() {
    final plan = _plan;
    if (plan == null || plan.isEmpty) return;
    Navigator.pop(context, (start: _start, entries: _entries()));
  }

  bool get _changed {
    final plan = _plan;
    if (plan == null) return false;
    for (final (index, row) in plan.reversed.indexed) {
      if (row.action != RebaseTodoAction.pick ||
          row.commit.sha != _start.commits[index]) {
        return true;
      }
    }
    return false;
  }

  Future<void> _cancel() async {
    if (_changed &&
        !await ConfirmDialog.show(
          context,
          title: 'Discard rebase changes?',
          body: 'You will lose your changes to the plan and commit messages.',
          confirmLabel: 'Discard',
          dangerous: true,
        )) {
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope<ConfirmedRebase>(
    canPop: !_changed,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_cancel());
    },
    child: _dialog(context),
  );

  Widget _dialog(BuildContext context) {
    final publications = {
      for (final row in _plan ?? const <_PlanRow>[])
        if (row.action == RebaseTodoAction.reword)
          row: ref.watch(publishedOnProvider((widget.repo, row.commit.sha))),
    };
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return AppDialog(
      title: 'Interactive rebase',
      subtitle:
          'Everything here goes on top of ${switch (_ontoSummary) {
            null || '' => widget.onto.short(),
            final summary => '“$summary” (${widget.onto.short()})',
          }}, which stays as it is',
      width: AppDialog.wide,
      content: FutureBuilder<List<CommitInfo>>(
        future: _commitsFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const AppLoadingState.detail();
          }
          if (snap.hasError) {
            return AppErrorState(
              message: 'Could not read the commits',
              detail: '${snap.error}',
            );
          }
          final commits = snap.data ?? const <CommitInfo>[];
          if (commits.isEmpty) {
            return Text(
              'No commits between ${widget.onto.short()} and HEAD.',
              style: typography.body.copyWith(color: palette.fg2),
            );
          }
          final plan = _plan!;
          final validationError = _validationError(plan);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Newest first — drag or use the arrows to reorder, or reword, '
                'squash, fixup or drop them. '
                'squash/fixup fold a commit into the one below it.',
                style: typography.meta.copyWith(color: palette.fg2),
              ),
              if (_published case (:final upstream, :final commits)) ...[
                SizedBox(height: spacing.xxs),
                Text(
                  '$commits of ${plan.length} commits already on $upstream.',
                  style: typography.meta.copyWith(color: palette.fg2),
                ),
              ],
              SizedBox(height: spacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: _planHeight),
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  itemCount: plan.length,
                  onReorderItem: (oldIndex, newIndex) {
                    setState(() {
                      plan.insert(newIndex, plan.removeAt(oldIndex));
                    });
                  },
                  itemBuilder: (context, i) => _PlanRowTile(
                    publication: publications[plan[i]],
                    key: ValueKey(plan[i].commit.sha.value),
                    index: i,
                    row: plan[i],
                    palette: palette,
                    isFirst: i == 0,
                    isLast: i == plan.length - 1,
                    onActionChanged: (a) =>
                        unawaited(_onActionChanged(plan[i], a)),
                    onMessageChanged: (text) => setState(
                      () => plan[i].typed = text.trim().isNotEmpty,
                    ),
                    onUp: () => _move(i, -1),
                    onDown: () => _move(i, 1),
                  ),
                ),
              ),
              if (validationError != null) AppDialogError(validationError),
            ],
          );
        },
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: _cancel,
        ),
        AppButton.primary(
          label: 'Start rebase',
          icon: Icons.playlist_play,
          onPressed:
              (_plan == null ||
                  _plan!.isEmpty ||
                  publications.values.any((value) => value.isLoading) ||
                  _validationError(_plan!) != null)
              ? null
              : _confirm,
        ),
      ],
    );
  }
}

class _PlanRowTile extends StatelessWidget {
  const _PlanRowTile({
    required this.publication,
    required this.index,
    required this.row,
    required this.palette,
    required this.isFirst,
    required this.isLast,
    required this.onActionChanged,
    required this.onMessageChanged,
    required this.onUp,
    required this.onDown,
    super.key,
  });
  final int index;
  final _PlanRow row;
  final AppPalette palette;
  final bool isFirst;
  final bool isLast;
  final ValueChanged<RebaseTodoAction> onActionChanged;
  final ValueChanged<String> onMessageChanged;
  final AsyncValue<String?>? publication;
  final VoidCallback onUp;
  final VoidCallback onDown;

  static const double _actionWidth = 132;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final dropped = row.action == RebaseTodoAction.drop;
    return Container(
      padding: EdgeInsets.symmetric(vertical: spacing.xs),
      decoration: isLast
          ? null
          : BoxDecoration(
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Icon(
                    Icons.drag_indicator,
                    size: spacing.regularIconSize,
                    color: palette.fg3,
                  ),
                ),
              ),
              SizedBox(width: spacing.xs),
              SizedBox(
                width: _actionWidth,
                child: AppSelect<RebaseTodoAction>(
                  label: 'Action for ${row.commit.summary}',
                  value: row.action,
                  options: {
                    for (final a in RebaseTodoAction.values) a: _actionLabel(a),
                  },
                  onChanged: onActionChanged,
                ),
              ),
              SizedBox(width: spacing.sm),
              Text(
                row.commit.sha.short(),
                style: AppTypography.of(
                  context,
                ).monoSmall.copyWith(color: palette.fg2),
              ),
              SizedBox(width: spacing.sm),
              Expanded(
                child: Text(
                  row.commit.summary,
                  overflow: TextOverflow.ellipsis,
                  style: typography.body.copyWith(
                    color: dropped ? palette.fg2 : palette.fg0,
                    decoration: dropped
                        ? TextDecoration.lineThrough
                        : TextDecoration.none,
                  ),
                ),
              ),
              AppIconButton(
                icon: Icons.keyboard_arrow_up,
                tooltip: 'Move up',
                onPressed: isFirst ? null : onUp,
              ),
              AppIconButton(
                icon: Icons.keyboard_arrow_down,
                tooltip: 'Move down',
                onPressed: isLast ? null : onDown,
              ),
            ],
          ),
          if (publication case final value?) PublishedWarning(value),
          if (row.wantsMessage)
            Padding(
              padding: EdgeInsets.only(left: spacing.xl, top: spacing.xs),
              child: TextField(
                controller: row.messageController,
                onChanged: onMessageChanged,
                maxLines: 4,
                minLines: 2,
                style: typography.body.copyWith(color: palette.fg0),
                decoration: appInputDecoration(
                  context,
                  label: row.action == RebaseTodoAction.squash
                      ? "Combined message (leave empty to keep git's)"
                      : 'New commit message',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _actionLabel(RebaseTodoAction a) => switch (a) {
  RebaseTodoAction.pick => 'pick',
  RebaseTodoAction.reword => 'reword',
  RebaseTodoAction.squash => 'squash',
  RebaseTodoAction.fixup => 'fixup',
  RebaseTodoAction.drop => 'drop',
};
