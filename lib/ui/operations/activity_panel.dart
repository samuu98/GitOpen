import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_command.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/other_repo_name.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/undo_actions.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The entry Activity opens at, until it has.
final _askedEntryProvider = StateProvider<String?>((_) => null);

/// Shows Activity with the entry [id] open.
void showActivityEntry(WidgetRef ref, String id) {
  ref.read(_askedEntryProvider.notifier).state = id;
  showView(ref, MainView.activity);
}

/// The operations of this session, with the git commands of each and what git
/// said.
class ActivityPanel extends ConsumerStatefulWidget {
  const ActivityPanel({super.key});

  @override
  ConsumerState<ActivityPanel> createState() => _ActivityPanelState();
}

class _ActivityPanelState extends ConsumerState<ActivityPanel> {
  final Set<String> _expanded = {};
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    ref.listenManual(_askedEntryProvider, (_, asked) {
      if (asked == null) return;
      _expanded.add(asked);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(_askedEntryProvider.notifier).state = null;
        // The entries of the toasts are the newest ones.
        if (_scroll.hasClients) _scroll.jumpTo(0);
        setState(() {});
      });
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ops = ref.watch(operationsProvider);
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: spacing.panel,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Activity',
                  style: AppTypography.of(
                    context,
                  ).title.copyWith(color: palette.fg0),
                ),
              ),
              if (ref.watch(activeWorkspaceIdProvider) != null) ...[
                AppButton.secondary(
                  label: 'Recover lost work',
                  onPressed: () => showView(ref, MainView.recover),
                ),
                SizedBox(width: spacing.sm),
              ],
              AppButton.secondary(
                label: 'Clear completed',
                onPressed: ops.isEmpty
                    ? null
                    : () => ref
                          .read(operationsProvider.notifier)
                          .clearCompleted(),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: palette.border),
        Expanded(
          child: ops.isEmpty
              ? const AppEmptyState(
                  icon: Icons.done_all,
                  title: 'Nothing has run yet',
                )
              : PageList(
                  child: ListView.builder(
                    controller: _scroll,
                    itemCount: ops.length,
                    itemBuilder: (_, i) => _Row(
                      key: ValueKey(ops[i].id),
                      op: ops[i],
                      expanded: _expanded.contains(ops[i].id),
                      onToggle: () => setState(() {
                        if (!_expanded.remove(ops[i].id)) {
                          _expanded.add(ops[i].id);
                        }
                      }),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _Row extends ConsumerWidget {
  const _Row({
    required this.op,
    required this.expanded,
    required this.onToggle,
    super.key,
  });
  final RunningOperation op;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final radii = AppRadii.of(context);
    final typography = AppTypography.of(context);
    final caption = typography.caption.copyWith(color: palette.fg2);
    final repository = switch (op.repo) {
      final repo? => ref.watch(otherRepoNameProvider(repo)) ??
          repo.displayName,
      null => null,
    };
    // The start of an operation that stopped at a conflict and still waits.
    final waiting = switch (op) {
      RunningOperation(point: null, :final repo?, finishedAt: final end?) =>
        switch (ref.watch(waitingPointProvider(repo)).value?.createdAt) {
          final at? => !at.isBefore(op.startedAt) && !at.isAfter(end),
          null => false,
        },
      _ => false,
    };
    final (icon, color) = switch (op.status) {
      OperationStatus.running ||
      OperationStatus.pending => (Icons.refresh, palette.accentRemote),
      OperationStatus.success => (Icons.check_circle, palette.accentCurrent),
      OperationStatus.failed => (Icons.error, palette.accentErr),
      OperationStatus.cancelled => (Icons.block, palette.fg2),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onToggle,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: spacing.md,
              vertical: spacing.xs,
            ),
            child: Semantics(
              expanded: expanded,
              child: Row(
                children: [
                  Icon(icon, size: 14, color: color),
                  SizedBox(width: spacing.sm),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        text: op.title,
                        children: [
                          if (repository != null)
                            TextSpan(text: ' in $repository', style: caption),
                        ],
                      ),
                      style: typography.body.copyWith(color: palette.fg0),
                    ),
                  ),
                  SizedBox(width: spacing.md),
                  if (op.undone) ...[
                    Text(op.isUndo ? 'Done again' : 'Undone', style: caption),
                    SizedBox(width: spacing.md),
                  ],
                  if (waiting) ...[
                    Text('Abort takes it back', style: caption),
                    SizedBox(width: spacing.md),
                  ],
                  if (op.canUndo) ...[
                    AppButton.secondary(
                      label: op.isUndo ? 'Redo' : 'Undo',
                      compact: true,
                      onPressed: () => unawaited(
                        ref.read(undoActionsProvider).undo(context, op),
                      ),
                    ),
                    SizedBox(width: spacing.md),
                  ],
                  Text(
                    op.startedAt.toLocal().toString().substring(11, 19),
                    style: caption,
                  ),
                  SizedBox(width: spacing.xs),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 14,
                    color: palette.fg2,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (op.status == OperationStatus.running && op.phase.isNotEmpty ||
            op.status == OperationStatus.failed)
          Padding(
            padding: EdgeInsets.fromLTRB(
              spacing.md + 22,
              0,
              spacing.md,
              spacing.xs,
            ),
            child: Text(
              op.status == OperationStatus.running
                  ? op.phase
                  : op.errorMessage ?? op.stderrTail.lastOrNull ??
                        'Git did not say why.',
              style: op.status == OperationStatus.running
                  ? caption
                  : caption.copyWith(color: palette.accentErr),
            ),
          ),
        if (expanded)
          Padding(
            padding: EdgeInsets.fromLTRB(
              spacing.md + 22,
              spacing.xs,
              spacing.md,
              spacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (op.canUndo) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AppButton.secondary(
                      label: 'Recover to a new place…',
                      compact: true,
                      onPressed: () => unawaited(
                        ref
                            .read(undoActionsProvider)
                            .recover(op.repo!, op.point!),
                      ),
                    ),
                  ),
                  SizedBox(height: spacing.sm),
                ],
                if (op.commands.isNotEmpty)
                  _Commands(op: op)
                else if (op.stderrTail.isEmpty && op.errorMessage == null)
                  Text('No git command was recorded.', style: caption),
                if (op.stderrTail.isNotEmpty) ...[
                  SizedBox(height: spacing.xs),
                  Container(
                    padding: EdgeInsets.all(spacing.sm),
                    decoration: BoxDecoration(
                      color: palette.bg2,
                      borderRadius: radii.rowRadius,
                    ),
                    child: Text(
                      op.stderrTail.join('\n'),
                      style: typography.monoSmall.copyWith(color: palette.fg2),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

/// The git commands [op] ran, written for the shell of the user.
class _Commands extends StatelessWidget {
  const _Commands({required this.op});
  final RunningOperation op;

  static String _took(Duration time) => time.inSeconds < 1
      ? '${time.inMilliseconds} ms'
      : '${(time.inMilliseconds / 1000).toStringAsFixed(1)} s';

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final caption = typography.caption.copyWith(color: palette.fg2);
    final shell = defaultTargetPlatform == TargetPlatform.windows
        ? UserShell.powerShell
        : UserShell.sh;
    final folder = op.repo?.path;
    String text(GitCommand command) => command.line(shell, from: folder);
    final whole = op.commands.where((command) => !command.hasInput);
    return Container(
      padding: EdgeInsets.all(spacing.sm),
      decoration: BoxDecoration(
        color: palette.bg2,
        borderRadius: AppRadii.of(context).rowRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  folder == null
                      ? 'Git commands'
                      : 'Git commands, run in $folder',
                  style: caption,
                ),
              ),
              AppButton.secondary(
                label: 'Copy all',
                compact: true,
                tooltip: whole.length == op.commands.length
                    ? null
                    : 'Without the ones that read input from the app',
                onPressed: whole.isEmpty
                    ? null
                    : () => unawaited(
                        Clipboard.setData(
                          ClipboardData(text: whole.map(text).join('\n')),
                        ),
                      ),
              ),
            ],
          ),
          for (final command in op.commands)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: spacing.xs),
                    child: SelectableText(
                      text(command),
                      style: typography.monoSmall.copyWith(color: palette.fg0),
                    ),
                  ),
                ),
                SizedBox(width: spacing.md),
                Padding(
                  padding: EdgeInsets.symmetric(vertical: spacing.xs),
                  child: Text(
                    [
                      if (command.hasInput) 'reads input from the app',
                      if (command.exitCode case final code?)
                        'exit $code'
                      else
                        'stopped',
                      if (command.time case final time?) _took(time),
                    ].join(', '),
                    // Git also answers a question with an exit code.
                    style:
                        command.exitCode == 0 ||
                            op.status == OperationStatus.success
                        ? caption
                        : caption.copyWith(color: palette.accentErr),
                  ),
                ),
                AppIconButton(
                  icon: Icons.copy,
                  tooltip: 'Copy this command',
                  size: 24,
                  iconSize: 13,
                  onPressed: () => unawaited(
                    Clipboard.setData(ClipboardData(text: text(command))),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
