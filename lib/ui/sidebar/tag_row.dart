import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// One tag in the Tags section, with checkout / push / delete context menu.
class TagRow extends ConsumerWidget {
  const TagRow({
    required this.tag,
    required this.repo,
    super.key,
    this.focusNode,
  });
  final Tag tag;
  final RepoLocation repo;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(busyProvider);
    final pending =
        busy.isRunning('${repo.id.value}/tag-delete:${tag.name}') ||
        busy.isRunning('${repo.id.value}/push-tag:${tag.name}');
    // A second checkout while one is in flight would race git's index lock,
    // so any checkout in this repository disables the double click too.
    final checkingOut = busy.actions.any(
      (a) => a.running && a.key.startsWith('${repo.id.value}/checkout:'),
    );
    return SidebarRowSurface(
      focusNode: focusNode,
      semanticLabel: 'Tag ${tag.name}',
      onTap: pending ? null : () => revealCommit(ref, repo, tag.targetSha),
      // The checkout refreshes the sidebar through the runner; no extra
      // invalidation here.
      onDoubleTap: pending || checkingOut
          ? null
          : () => unawaited(
              safeCheckout(
                context: context,
                ref: ref,
                repo: repo,
                targetRef: tag.fullName,
                detach: true,
              ),
            ),
      onSecondaryTapDown: pending
          ? null
          : (details) => _showContextMenu(context, ref, details.globalPosition),
      child: Padding(
        padding: const EdgeInsets.only(
          left: kSidebarRowIndent - 1,
          right: 26,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                tag.name,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: AppPalette.of(context).fg2),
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
          value: 'checkout',
          label: 'Checkout',
          icon: Icons.swap_horiz,
        ),
        AppMenuItem(value: 'push_tag', label: 'Push tag', icon: Icons.upload),
        AppMenuDivider(),
        AppMenuItem(
          value: 'delete_tag',
          label: 'Delete tag',
          icon: Icons.delete_outline,
          danger: true,
        ),
      ],
    );

    if (selected == null || !context.mounted) return;

    switch (selected) {
      case 'checkout':
        await safeCheckout(
          context: context,
          ref: ref,
          repo: repo,
          targetRef: tag.fullName,
          detach: true,
        );

      case 'push_tag':
        String? remote;
        if (ref.read(appSettingsProvider).confirmPushPull) {
          final found = await ref
              .read(gitActionsServiceProvider)
              .pushRemote(repo);
          if (!context.mounted) return;
          switch (found) {
            case GitFailure(:final message):
              ref
                  .read(actionFeedbackProvider)
                  .showActionFailure(message, repo: repo);
              return;
            case GitSuccess(:final value):
              remote = value;
          }
          final where = redactSecrets(remote);
          final confirmed = await ConfirmDialog.show(
            context,
            title: 'Push tag to $where?',
            body: 'This sends the tag "${tag.name}" to $where.',
            confirmLabel: 'Push tag',
          );
          if (!confirmed || !context.mounted) return;
        }
        await ref
            .read(gitActionsControllerProvider)
            .pushTag(context, repo, tag.name, remote: remote);

      case 'delete_tag':
        if (!context.mounted) return;
        final confirmed = await ConfirmDialog.show(
          context,
          title: 'Delete tag?',
          body:
              'Tag "${tag.name}" is deleted here. On a server it stays. '
              '$restorePointNote',
          confirmLabel: 'Delete',
          dangerous: true,
        );
        if (!confirmed) return;
        if (!context.mounted) return;
        await ref.read(gitActionsControllerProvider).deleteTag(repo, tag.name);
    }
  }
}
