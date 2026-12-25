import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// One submodule in the Submodules section: status badge + update context
/// menu.
class SubmoduleRow extends ConsumerWidget {
  const SubmoduleRow({
    required this.submodule,
    required this.repo,
    super.key,
    this.focusNode,
  });
  final Submodule submodule;
  final RepoLocation repo;
  final FocusNode? focusNode;

  bool get _isUninitialized =>
      submodule.status == SubmoduleStatus.uninitialized;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final pending = ref
        .watch(busyProvider)
        .isRunning('${repo.id.value}/submodule-update:${submodule.path}');
    return SidebarRowSurface(
      focusNode: focusNode,
      semanticLabel: 'Submodule ${submodule.path}, ${submodule.status.name}',
      onSecondaryTapDown: pending
          ? null
          : (details) => _showContextMenu(context, ref, details.globalPosition),
      // Initialized submodules point at a real commit; reveal it in the
      // graph. Uninitialized ones still record the expected SHA, but it may
      // not be present locally yet, so tapping is a no-op there.
      onTap: pending || _isUninitialized
          ? null
          : () => revealCommit(ref, submodule.sha),
      child: Padding(
        padding: const EdgeInsets.only(left: kSidebarRowIndent - 1, right: 26),
        child: Row(
          children: [
            Expanded(
              child: Text(
                submodule.path,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: palette.fg2),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              submodule.sha.short(),
              style: AppTypography.of(
                context,
              ).monoSmall.copyWith(color: palette.fg2),
            ),
            const SizedBox(width: 6),
            if (pending)
              SizedBox(
                width: AppSpacing.of(context).compactIconSize,
                height: AppSpacing.of(context).compactIconSize,
                child: const CircularProgressIndicator(strokeWidth: 2),
              )
            else
              _SubmoduleStatusBadge(status: submodule.status),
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
      entries: [
        if (_isUninitialized)
          const AppMenuItem(
            value: 'init',
            label: 'Init & update',
            icon: Icons.download_for_offline_outlined,
          )
        else
          const AppMenuItem(
            value: 'update',
            label: 'Update',
            icon: Icons.sync,
          ),
      ],
    );
    if (selected == null || !context.mounted) return;
    final write = ref.read(gitWriteOperationsProvider);
    final feedback = ref.read(actionFeedbackProvider);
    // `init` and `update` both go through updateSubmodule; `init: true`
    // additionally registers + clones an uninitialized submodule.
    final run = await ref
        .read(actionRunnerProvider)
        .runAndRefresh(
          key: 'submodule-update:${submodule.path}',
          repo: repo,
          scopes: const {RefreshScope.sidebar, RefreshScope.status},
          label: 'Updating submodule…',
          action: () => write.updateSubmodule(
            repo,
            submodule.path,
            init: selected == 'init',
          ),
          failed: (result) => result is GitFailure<void>,
        );
    if (run.value case GitFailure<void>(:final message)) {
      feedback.showActionFailure(message);
    }
  }
}

class _SubmoduleStatusBadge extends StatelessWidget {
  const _SubmoduleStatusBadge({required this.status});
  final SubmoduleStatus status;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final (label, color, ground) = switch (status) {
      SubmoduleStatus.uninitialized => ('uninit', palette.fg2, palette.bg3),
      SubmoduleStatus.upToDate => ('ok', palette.onAdded, palette.addedBg),
      SubmoduleStatus.modified => (
        'modified',
        palette.accentWarn,
        palette.warnBg,
      ),
      SubmoduleStatus.mergeConflict => (
        'conflict',
        palette.accentErr,
        palette.removedBg,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: ground,
        borderRadius: AppRadii.of(context).signRadius,
      ),
      child: Text(
        label,
        style: AppTypography.of(context).caption.copyWith(color: color),
      ),
    );
  }
}
