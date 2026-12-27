import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/other_repo_name.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/undo_actions.dart';
import 'package:gitopen/ui/operations/activity_panel.dart';
import 'package:gitopen/ui/operations/sync_operations.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class ToastOverlay extends ConsumerStatefulWidget {
  const ToastOverlay({super.key});

  @override
  ConsumerState<ToastOverlay> createState() => _ToastOverlayState();
}

class _ToastOverlayState extends ConsumerState<ToastOverlay> {
  // Operation ids the user explicitly dismissed via the X button.
  final Set<String> _dismissed = {};

  // Rebuilds when the 10-second window of the first finished toast on screen
  // elapses (operationsProvider only fires on state changes, not on time
  // passing).
  Timer? _expiry;

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ops = ref.watch(operationsProvider);
    // An error is about what was on screen when it came.
    ref.listen(activeWorkspaceIdProvider, (_, now) {
      _dismissed.addAll([
        for (final op in ref.read(operationsProvider))
          if (op.status == OperationStatus.failed &&
              (op.repo == null || op.repo!.id != now))
            op.id,
      ]);
      setState(() {});
    });
    // What a button of the bar already tells.
    final told = ref.watch(syncOperationsProvider).told;
    final now = DateTime.now();
    final visible = ops
        .where((o) {
          final offersUndo = o.canUndo && o.status == OperationStatus.success;
          if (o.quiet ||
              _dismissed.contains(o.id) ||
              (told.contains(o.id) && !offersUndo)) {
            return false;
          }
          if (o.status == OperationStatus.running ||
              o.status == OperationStatus.pending) {
            return true;
          }
          if (o.finishedAt == null) return false;
          return now.difference(o.finishedAt!) < noticeDuration;
        })
        .take(3)
        .toList();

    _expiry?.cancel();
    final ends = [for (final op in visible) ?op.finishedAt]..sort();
    _expiry = ends.isEmpty
        ? null
        : Timer(
            ends.first.add(noticeDuration).difference(now),
            () => setState(() {}),
          );

    if (visible.isEmpty) return const SizedBox.shrink();

    return Positioned(
      left: 0,
      right: 0,
      bottom: footHeight + AppSpacing.of(context).xl,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final op in visible)
            _ToastItem(
              op: op,
              onDismiss: () => setState(() => _dismissed.add(op.id)),
            ),
        ],
      ),
    );
  }
}

class _ToastItem extends ConsumerWidget {
  const _ToastItem({required this.op, required this.onDismiss});
  final RunningOperation op;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The ground is the ink of the window, so what is on it takes the colours
    // of the other theme.
    final theme = Theme.of(context);
    final ground = AppPalette.of(context).fg0;
    final palette = theme.brightness == Brightness.dark
        ? AppPalette.light()
        : AppPalette.dark();
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final small = typography.caption.copyWith(color: palette.fg2);
    final isError = op.status == OperationStatus.failed;
    final isRunning = op.status == OperationStatus.running;
    final other = isError && op.repo != null ? _otherRepo(ref, op.repo!) : null;
    return Theme(
      data: theme.copyWith(extensions: [...theme.extensions.values, palette]),
      child: Container(
        margin: EdgeInsets.only(top: spacing.sm),
        constraints: const BoxConstraints(maxWidth: 420, minWidth: 280),
        child: Material(
          color: ground,
          borderRadius: AppRadii.of(context).panelRadius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => showView(ref, MainView.activity),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        if (isRunning)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(
                            isError
                                ? Icons.error_outline
                                : Icons.check_circle_outline,
                            size: 16,
                            color: isError
                                ? palette.accentErr
                                : palette.accentCurrent,
                          ),
                        SizedBox(width: spacing.sm),
                        Expanded(
                          child: Text(
                            op.title,
                            style: typography.body.copyWith(color: palette.fg0),
                          ),
                        ),
                        if (isRunning && op.onCancel != null)
                          AppIconButton(
                            icon: Icons.stop_circle_outlined,
                            tooltip: 'Cancel',
                            onPressed: () => ref
                                .read(operationsProvider.notifier)
                                .cancel(op.id),
                          ),
                        if (op.canUndo &&
                            op.status == OperationStatus.success) ...[
                          SizedBox(width: spacing.sm),
                          _TextAction(
                            label: op.isUndo ? 'Redo' : 'Undo',
                            about: UndoActions.actionOf(op),
                            style: typography.bodyStrong,
                            onTap: () {
                              onDismiss();
                              unawaited(
                                ref.read(undoActionsProvider).undo(context, op),
                              );
                            },
                          ),
                          SizedBox(width: spacing.sm),
                        ],
                        AppIconButton(
                          icon: Icons.close,
                          tooltip: 'Dismiss',
                          onPressed: onDismiss,
                        ),
                      ],
                    ),
                    if (isRunning) ...[
                      SizedBox(height: spacing.xs),
                      LinearProgressIndicator(value: op.progress, minHeight: 3),
                      if (op.phase.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(top: spacing.xxs),
                          child: Text(op.phase, style: small),
                        ),
                    ],
                    if (isError && op.errorMessage != null)
                      Padding(
                        padding: EdgeInsets.only(top: spacing.xxs),
                        child: Text(
                          op.errorMessage!,
                          style: small.copyWith(color: palette.accentErr),
                        ),
                      ),
                    if (isError && op.repo != null)
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: spacing.xs),
                        child: Text(
                          'In ${other ?? op.repo!.displayName}',
                          style: small,
                        ),
                      ),
                    if (other != null)
                      AppButton.secondary(
                        label: 'Open ${op.repo!.displayName}',
                        compact: true,
                        onPressed: () {
                          ref.read(activeWorkspaceIdProvider.notifier).state =
                              op.repo!.id;
                          // Where a conflict is solved too.
                          showView(ref, MainView.graph);
                        },
                      ),
                    if (!isRunning && op.commands.isNotEmpty)
                      _TextAction(
                        label: 'Git commands',
                        about: op.label,
                        style: typography.caption,
                        onTap: () => showActivityEntry(ref, op.id),
                      ),
                    if (isError && op.onRetry != null)
                      Align(
                        alignment: Alignment.centerRight,
                        child: AppButton.secondary(
                          label: op.retryLabel,
                          icon: op.retryLabel == 'Retry' ? Icons.refresh : null,
                          compact: true,
                          onPressed: () {
                            onDismiss();
                            op.onRetry!();
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The name of [repo] when it is open but not the one on screen.
String? _otherRepo(WidgetRef ref, RepoLocation repo) {
  final open = ref.watch(activeWorkspaceIdProvider);
  if (open == null || open == repo.id) return null;
  final isKnown = ref.watch(
    workspaceManagerProvider.select(
      (all) => all.any((workspace) => workspace.location.id == repo.id),
    ),
  );
  return isKnown ? ref.watch(otherRepoNameProvider(repo)) : null;
}

/// An underlined word of a toast that does something about [about].
class _TextAction extends StatelessWidget {
  const _TextAction({
    required this.label,
    required this.about,
    required this.style,
    required this.onTap,
  });
  final String label;
  final String about;
  final TextStyle style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = AppPalette.of(context).fg0;
    final spacing = AppSpacing.of(context);
    return AppInteractiveSurface(
      onTap: onTap,
      semanticLabel: '$label: $about',
      alignment: null,
      padding: EdgeInsets.symmetric(vertical: spacing.xs),
      child: (context, visual) => Text(
        label,
        style: style.copyWith(
          color: color,
          decoration: TextDecoration.underline,
          decorationColor: color,
        ),
      ),
    );
  }
}
