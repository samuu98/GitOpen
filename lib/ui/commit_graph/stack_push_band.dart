import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/action_band.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/stack_push.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';

/// Offers to push the branches the update of a stack moved. Nothing is pushed
/// without it.
class StackPushBand extends ConsumerWidget {
  const StackPushBand({required this.repo, super.key});

  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moved = ref.watch(stackPushProvider(repo)).value ?? const [];
    if (moved.isEmpty) return const SizedBox.shrink();
    // A push would take away what somebody else put there.
    final targets = [
      for (final (:target, :unknown) in moved)
        if (unknown == null) target,
    ];
    final one = targets.length == 1;
    final names = namesOf([for (final target in targets) target.branch]);
    return ActionBand(
      text: [
        if (targets.isNotEmpty)
          'The server does not have the updated $names yet.',
        for (final (:target, :unknown) in moved)
          if (unknown != null) _theirs(target, unknown),
      ].join(' '),
      actions: [
        if (targets.isNotEmpty)
          AppButton(
            kind:
                ref.watch(openStackProvider(repo.id)) != null ||
                    ref.watch(openPreviewProvider(repo.id)) != null ||
                    (ref.watch(repoStatusProvider(repo)).value?.hasConflicts ??
                        false)
                ? AppButtonKind.secondary
                : AppButtonKind.primary,
            compact: true,
            label: one ? 'Push it…' : 'Push ${targets.length} branches…',
            onPressed: () => unawaited(_push(context, ref, targets)),
          ),
        AppButton.secondary(
          compact: true,
          label: 'Not now',
          onPressed: () =>
              ref.read(movedBranchesProvider(repo.id).notifier).state =
                  const {},
        ),
      ],
    );
  }

  /// The commits of the server that the branch of [target] does not know.
  static String _theirs(ForcePushTarget target, UnknownCommits unknown) {
    final UnknownCommits(:count, :first) = unknown;
    return '${target.destination} has '
        '${count == 1 ? '1 commit' : '$count commits'} on the server that '
        'yours does not know: ${first.take(3).join(', ')}'
        '${count > 3 ? ' and ${count - 3} more' : ''}.';
  }

  Future<void> _push(
    BuildContext context,
    WidgetRef ref,
    List<ForcePushTarget> targets,
  ) async {
    final replaced = targets
        .map(
          (target) =>
              '"${target.destination}" on "${target.remote}", last seen at '
              '${target.expected!.substring(0, 7)}, with '
              '${target.sha.substring(0, 7)}',
        )
        .join('\n');
    final confirmed = await ConfirmDialog.show(
      context,
      title: targets.length == 1
          ? 'Force push ${targets.single.branch}?'
          : 'Force push ${targets.length} branches?',
      body:
          'This replaces on the server:\n\n$replaced\n\n'
          'A branch that is not where it was last seen is left alone. If one '
          'has commits yours does not know, you are asked again.',
      confirmLabel: 'Force push',
      hold: true,
    );
    if (!confirmed || !context.mounted) return;
    await ref
        .read(gitActionsControllerProvider)
        .forcePushAll(context, repo, targets);
  }
}
