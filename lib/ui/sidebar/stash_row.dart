import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';

/// One stash in the Stashes section, with apply / pop / drop context menu.
class StashRow extends ConsumerWidget {
  const StashRow({
    required this.stash,
    required this.repo,
    super.key,
    this.focusNode,
  });
  final Stash stash;
  final RepoLocation repo;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(busyProvider);
    final pending =
        busy.isRunning('${repo.id.value}/stash-restore:${stash.index}') ||
        busy.isRunning('${repo.id.value}/stash-drop:${stash.index}');
    return SidebarRowSurface(
      focusNode: focusNode,
      semanticLabel: stash.displayName,
      tooltip: stash.displayName,
      onSecondaryTapDown: pending
          ? null
          : (details) => _showContextMenu(context, ref, details.globalPosition),
      onTap: pending
          ? null
          : () => StashActions(context, ref).viewStashes(repo, selected: stash),
      child: Padding(
        padding: const EdgeInsets.only(left: kSidebarRowIndent - 1, right: 26),
        child: Row(
          children: [
            Expanded(
              // The row says it already.
              child: ExcludeSemantics(
                child: Text(
                  stash.displayName,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: AppPalette.of(context).fg2),
                ),
              ),
            ),
            if (pending)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset globalPos,
  ) async {
    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPos,
      entries: const [
        AppMenuItem(
          value: 'apply',
          label: 'Apply',
          icon: Icons.file_download_outlined,
        ),
        AppMenuItem(value: 'pop', label: 'Pop', icon: Icons.upload_outlined),
        AppMenuDivider(),
        AppMenuItem(
          value: 'drop',
          label: 'Drop',
          icon: Icons.delete_outline,
          danger: true,
        ),
      ],
    );

    if (selected == null || !context.mounted) return;
    final actions = ref.read(gitActionsControllerProvider);

    switch (selected) {
      case 'apply':
        await actions.stashApply(context, repo, stash);

      case 'pop':
        await actions.stashPop(context, repo, stash);

      case 'drop':
        if (!context.mounted) return;
        final confirmed = await ConfirmDialog.show(
          context,
          title: 'Drop stash?',
          body:
              '"stash@{${stash.index}}: ${stash.message}" will be dropped. '
              '$restorePointNote',
          confirmLabel: 'Drop',
          hold: true,
        );
        if (!confirmed || !context.mounted) return;
        await actions.stashDrop(repo, stash);
    }
  }
}
