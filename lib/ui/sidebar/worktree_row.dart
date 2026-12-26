import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/dialogs/remove_worktree_dialog.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:path/path.dart' as p;

/// One worktree in the Worktrees section. Tapping opens it as a workspace;
/// the context menu can also remove a linked worktree.
class WorktreeRow extends ConsumerWidget {
  const WorktreeRow({
    required this.worktree,
    required this.repo,
    super.key,
    this.focusNode,
  });
  final Worktree worktree;
  final RepoLocation repo;
  final FocusNode? focusNode;

  bool get _isThisCheckout => p.equals(worktree.path, repo.path);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final label =
        worktree.branch ??
        (worktree.isDetached
            ? (worktree.headSha?.short() ?? 'detached')
            : 'bare');
    return SidebarRowSurface(
      focusNode: focusNode,
      semanticLabel: 'Worktree ${p.basename(worktree.path)} on $label',
      onSecondaryTapDown: (details) =>
          _showContextMenu(context, ref, details.globalPosition),
      onTap: _isThisCheckout ? null : () => _open(ref),
      child: Padding(
        // Glyph-led row (like a branch leaf): pad to the glyph column and
        // let the marker box carry the label out to the label column.
        padding: const EdgeInsets.only(
          left: kSidebarRowGlyphIndent - 1,
          right: 26,
        ),
        child: Row(
          children: [
            SizedBox(
              width: kSidebarGlyphColumnWidth,
              child: _isThisCheckout
                  ? Text(
                      '✓',
                      style: AppTypography.of(
                        context,
                      ).caption.copyWith(color: palette.onAdded),
                    )
                  : null,
            ),
            const SizedBox(width: kSidebarGlyphGap),
            Expanded(
              child: Tooltip(
                message: worktree.path,
                waitDuration: const Duration(milliseconds: 500),
                child: Text(
                  p.basename(worktree.path),
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: palette.fg2),
                ),
              ),
            ),
            const SizedBox(width: 6),
            // Flexible, not a bare Text: a long branch name (they are
            // routinely longer than the whole panel) demanded its full
            // intrinsic width, which starved the Expanded above it down
            // to ZERO — the worktree's folder name vanished and the row
            // rendered as a lone tick followed by an overflowing branch
            // name, which read as a tick stranded far from its label.
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: AppTypography.of(
                  context,
                ).meta.copyWith(color: palette.fg2),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(WidgetRef ref) async {
    // Another repository can take this row away while the folder answers.
    final manager = ref.read(workspaceManagerProvider.notifier);
    final activeNotifier = ref.read(activeWorkspaceIdProvider.notifier);
    final awaited = askForRepository(ProviderScope.containerOf(ref.context));
    final ops = ref.read(operationsProvider.notifier);
    final opId = ops.start(OpKind.other, 'Open worktree');
    try {
      final ws = await manager.open(worktree.path);
      if (awaited()) activeNotifier.state = ws.location.id;
      ops.finishSuccess(opId);
    } on Object catch (error) {
      ops.finishFailure(opId, '$error');
    }
  }

  Future<void> _showContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset globalPos,
  ) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPos,
      entries: [
        const AppMenuItem(
          value: 'open',
          label: 'Open as workspace',
          icon: Icons.open_in_new,
        ),
        if (!_isThisCheckout)
          const AppMenuItem(
            value: 'remove',
            label: 'Remove worktree',
            icon: Icons.delete_outline,
            danger: true,
          ),
      ],
    );
    if (selected == null ||
        !navigator.mounted ||
        !isOnScreen(navigator.context, repo)) {
      return;
    }

    switch (selected) {
      case 'open':
        await _open(ref);

      case 'remove':
        await RemoveWorktreeDialog.show(
          navigator.context,
          repo: repo,
          worktree: worktree,
        );
    }
  }
}
