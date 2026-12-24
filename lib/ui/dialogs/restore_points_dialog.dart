import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/restore_point_list_provider.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

/// Lists the restore points of a repository and brings one back, in place or
/// as a copy in a new folder.
class RestorePointsDialog extends ConsumerStatefulWidget {
  const RestorePointsDialog({required this.repo, super.key});
  final RepoLocation repo;

  static Future<void> show(BuildContext context, RepoLocation repo) =>
      showDialog(
        context: context,
        builder: (_) => RestorePointsDialog(repo: repo),
      );

  @override
  ConsumerState<RestorePointsDialog> createState() =>
      _RestorePointsDialogState();
}

class _RestorePointsDialogState extends ConsumerState<RestorePointsDialog> {
  static final _dateFmt = DateFormat('yyyy-MM-dd HH:mm');
  static final _folderFmt = DateFormat('yyyy-MM-dd-HHmmss');

  bool _picking = false;
  final _outcomeKey = GlobalKey();

  /// How the last action on a point ended, shown above the list.
  ({RestorePoint point, String message, bool failed})? _outcome;

  /// False as soon as the dialog starts closing, while it is still mounted.
  bool get _onScreen => mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  String _when(RestorePoint point) =>
      _dateFmt.format(point.createdAt.toLocal());

  @override
  Widget build(BuildContext context) {
    final running = ref.watch(
      busyProvider.select(
        (busy) =>
            busy.isRunning('${widget.repo.id.value}/$restorePointActionKey'),
      ),
    );
    final busy = running || _picking;
    return AppDialog(
      title: 'Restore points',
      subtitle:
          'Bring back what an action removed or changed in the last '
          '${restorePointLifetime.inDays} days',
      width: 640,
      busy: busy,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_outcome != null) ...[
            _buildOutcome(context, busy: busy),
            SizedBox(height: AppSpacing.of(context).md),
          ],
          SizedBox(height: 380, child: _buildPoints(context, busy: busy)),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Close',
          onPressed: () => Navigator.pop(context),
          autofocus: true,
        ),
      ],
    );
  }

  Widget _buildPoints(BuildContext context, {required bool busy}) {
    final list = restorePointListProvider(widget.repo);
    return switch (ref.watch(list)) {
      AsyncValue(isLoading: true, hasValue: false) =>
        const AppLoadingState.detail(),
      AsyncValue(:final error?) => AppErrorState(
        message: 'Could not load the restore points',
        detail: '$error',
        onRetry: () => ref.invalidate(list),
      ),
      AsyncValue(value: final points?) when points.isNotEmpty =>
        ListView.separated(
          itemCount: points.length,
          separatorBuilder: (context, _) => Divider(
            height: 1,
            thickness: 1,
            color: AppPalette.of(context).border,
          ),
          itemBuilder: (context, i) =>
              _buildPoint(context, points[i], busy: busy),
        ),
      _ => const AppEmptyState(
        icon: Icons.settings_backup_restore,
        title: 'Nothing to bring back yet',
        message:
            'Discarding changes, deleting a branch, resetting or dropping a '
            'stash saves a restore point here first.',
      ),
    };
  }

  Widget _buildPoint(
    BuildContext context,
    RestorePoint point, {
    required bool busy,
  }) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final servers = point.serverBranches.keys.toList();
    return Padding(
      padding: spacing.row,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  point.action,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: typography.body.copyWith(color: palette.fg0),
                ),
                Text(
                  _when(point),
                  style: typography.caption.copyWith(color: palette.fg2),
                ),
                if (servers.isNotEmpty)
                  Text(
                    'Deleted on the server: ${shortList(servers)}',
                    style: typography.caption.copyWith(color: palette.fg2),
                  ),
                if (!point.complete)
                  Text(
                    'This action did not finish, so it can only be copied to '
                    'a new folder.',
                    style: typography.caption.copyWith(
                      color: palette.accentWarn,
                    ),
                  ),
              ],
            ),
          ),
          if (point.complete) ...[
            SizedBox(width: spacing.sm),
            AppButton.secondary(
              label: 'Restore',
              compact: true,
              onPressed: busy ? null : () => _restore(point),
            ),
          ],
          SizedBox(width: spacing.sm),
          _copyButton(point, busy: busy),
        ],
      ),
    );
  }

  Widget _copyButton(RestorePoint point, {required bool busy}) =>
      AppButton.secondary(
        label: 'Copy to a new folder…',
        compact: true,
        onPressed: busy ? null : () => _copy(point),
      );

  Widget _buildOutcome(BuildContext context, {required bool busy}) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final (:point, :message, :failed) = _outcome!;
    final accent = failed ? palette.accentErr : palette.accentCurrent;
    return Semantics(
      key: _outcomeKey,
      container: true,
      liveRegion: true,
      child: Container(
        padding: spacing.panel,
        decoration: BoxDecoration(
          color: palette.bg1,
          border: Border.all(color: accent),
          borderRadius: AppRadii.of(context).panelRadius,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  failed ? Icons.error_outline : Icons.check_circle_outline,
                  size: spacing.regularIconSize,
                  color: accent,
                ),
                SizedBox(width: spacing.xs),
                Expanded(
                  child: Text(
                    point.action,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                ),
              ],
            ),
            SizedBox(height: spacing.xxs),
            // Git can name every file it found changed.
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 120),
              child: SingleChildScrollView(
                child: SelectableText(
                  message,
                  style: typography.body.copyWith(color: palette.fg2),
                ),
              ),
            ),
            if (failed) ...[
              SizedBox(height: spacing.sm),
              _copyButton(point, busy: busy),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _restore(RestorePoint point) async {
    final servers = point.serverBranches.keys.toList();
    final serverNote = servers.isEmpty
        ? ''
        : '\n\n${shortList(servers)} '
              '${servers.length == 1 ? 'stays' : 'stay'} removed on the '
              'server. To get the commits back, copy this point to a new '
              'folder.';
    final confirmed = await ConfirmDialog.show(
      context,
      title: 'Undo this action?',
      body:
          '${point.action}\n${_when(point)}\n\n'
          'What it removed or changed goes back to how it was before. If any '
          'of that has changed since, nothing is restored. You can undo the '
          'restore from this list.$serverNote',
      confirmLabel: 'Restore',
    );
    if (!confirmed || !mounted) return;
    setState(() => _outcome = null);
    final feedback = ref.read(actionFeedbackProvider);
    final result = await ref
        .read(gitActionsControllerProvider)
        .restorePoint(
          widget.repo,
          point.id,
          shownByCaller: () => _onScreen,
        );
    if (result.outcome == ActionOutcome.success) {
      feedback.showActionSuccess(
        '${servers.isEmpty ? 'Undone' : 'Undone on this computer'}: '
        '${point.action}',
      );
      if (mounted && _onScreen) Navigator.pop(context);
    } else {
      _show(point, result);
    }
  }

  Future<void> _copy(RestorePoint point) async {
    setState(() {
      _picking = true;
      _outcome = null;
    });
    final String? parent;
    try {
      parent = await ref
          .read(folderPickerProvider)
          .pickFolder('Folder for the copy');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (parent == null || !mounted) return;
    final repoPath = widget.repo.path;
    if (p.equals(repoPath, parent) || p.isWithin(repoPath, parent)) {
      _show(
        point,
        const ActionResult(
          ActionOutcome.failed,
          message:
              'Choose a folder outside this repository, or the copy would '
              'show up among its files.',
        ),
      );
      return;
    }
    final folder = p.join(
      parent,
      'gitopen-copy-${_folderFmt.format(DateTime.now())}',
    );
    final result = await ref
        .read(gitActionsControllerProvider)
        .recoverPoint(
          widget.repo,
          point.id,
          folder,
          shownByCaller: () => _onScreen,
        );
    _show(point, result);
  }

  void _show(RestorePoint point, ActionResult result) {
    final message = result.message;
    if (!mounted || message == null) return;
    setState(
      () => _outcome = (
        point: point,
        message: message,
        failed: result.outcome != ActionOutcome.success,
      ),
    );
    // A short window scrolls the dialog, and this appears at its top.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final outcome = _outcomeKey.currentContext;
      if (outcome != null) unawaited(Scrollable.ensureVisible(outcome));
    });
  }
}
