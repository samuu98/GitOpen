import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/delete_branch_dialog.dart';
import 'package:gitopen/ui/dialogs/reflog_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/toolbar/branch_picker_dialog.dart';
import 'package:gitopen/ui/toolbar/repo_action.dart';
import 'package:gitopen/ui/toolbar/toolbar_prompt.dart';

/// The branch actions that are not about one row of the drawer.
List<RepoActionEntry> branchActions(
  RepoLocation repo, {
  bool deleting = false,
}) => [
  AppMenuItem(
    icon: Icons.add,
    label: 'New branch from HEAD…',
    shortcut: 'newBranch',
    value: (context, ref) => BranchCreateDialog.show(context, repo),
  ),
  AppMenuItem(
    icon: Icons.swap_horiz,
    label: 'Switch branch…',
    value: (context, ref) => BranchActions(context, ref)._switchBranch(repo),
  ),
  AppMenuItem(
    icon: Icons.drive_file_rename_outline,
    label: 'Rename current branch…',
    value: (context, ref) => BranchActions(context, ref)._renameBranch(repo),
  ),
  const AppMenuDivider(),
  AppMenuItem(
    icon: Icons.history,
    label: 'View reflog',
    value: (context, ref) => ReflogDialog.show(context, repo),
  ),
  AppMenuItem(
    icon: Icons.settings_backup_restore,
    label: 'Recover lost work',
    value: (context, ref) async => showView(ref, MainView.recover),
  ),
  const AppMenuDivider(),
  AppMenuItem(
    icon: Icons.delete_outline,
    label: 'Delete branch…',
    danger: true,
    enabled: !deleting,
    value: (context, ref) => BranchActions(context, ref)._deleteBranch(repo),
  ),
  AppMenuItem(
    icon: Icons.delete_sweep_outlined,
    label: 'Delete merged branches…',
    danger: true,
    enabled: !deleting,
    value: (context, ref) => BranchActions(context, ref)._deleteMerged(repo),
  ),
];

/// "…" in the header of the local branches.
class BranchDropdown extends ConsumerWidget {
  const BranchDropdown({required this.repo, super.key});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppIconButton(
    icon: Icons.more_horiz,
    tooltip: 'Branch actions',
    onPressed: () => unawaited(
      showActionMenu(
        context,
        ref,
        branchActions(
          repo,
          deleting: ref
              .read(busyProvider)
              .isRunning('${repo.id.value}/branch-delete-batch'),
        ),
      ),
    ),
  );
}

class BranchActions {
  const BranchActions(this.context, this.ref);
  final BuildContext context;
  final WidgetRef ref;

  Future<void> _switchBranch(RepoLocation repo) async {
    final selected = await showDialog<String>(
      context: context,
      animationStyle: AnimationStyle.noAnimation,
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final locals = ref.watch(localBranchesProvider(repo));
          return BranchPickerDialog(
            title: 'Switch branch',
            branches: [
              if (!locals.hasError)
                for (final b in locals.value ?? const <Branch>[]) b.name,
            ],
            message: switch (locals) {
              AsyncError(:final error) => errorSentence(error),
              _ when !locals.hasValue => 'Reading branches…',
              _ when locals.value!.isEmpty => 'No local branches',
              _ => null,
            },
          );
        },
      ),
    );
    if (selected == null || !context.mounted || !isOnScreen(context, repo)) {
      return;
    }
    await safeCheckout(
      context: context,
      ref: ref,
      repo: repo,
      targetRef: selected,
    );
  }

  Future<void> _renameBranch(RepoLocation repo) async {
    final branches = await ref
        .read(gitReadOperationsProvider)
        .getBranches(repo);
    final current = branches.where((b) => b.isCurrent).firstOrNull;
    if (current == null || !context.mounted) return;
    final newName = await appPromptText(
      context,
      'Rename current branch',
      label: 'New name',
      initial: current.name,
    );
    if (newName == null || newName.trim().isEmpty || !context.mounted) return;
    await ref
        .read(gitActionsControllerProvider)
        .renameBranch(repo, current.name, newName.trim());
  }

  Future<void> _deleteBranch(RepoLocation repo) async {
    final branches = await ref
        .read(gitReadOperationsProvider)
        .getBranches(repo);
    final locals = branches.where((b) => !b.isRemote).toList();
    if (!context.mounted) return;
    final selected = await _showBranchPickerDialog(
      context,
      title: 'Delete branch',
      branches: locals.map((b) => b.name).toList(),
    );
    if (selected == null || !context.mounted) return;
    final branch = branches
        .where((b) => b.name == selected && !b.isRemote)
        .firstOrNull;
    if (branch == null) return;
    await DeleteBranchesDialog.show(
      context,
      repo: repo,
      branches: [branch],
      allBranches: branches,
    );
  }

  /// Offers the merged branches that nobody would miss.
  Future<void> _deleteMerged(RepoLocation repo) async {
    final inspector = ref.read(branchDeletionFlowProvider).inspector;
    final feedback = ref.read(actionFeedbackProvider);
    final pinned =
        ref.read(appSettingsProvider).pinnedBranches[repo.id.value] ?? const [];
    final List<Branch> branches;
    final MainBranch? main;
    final Set<String> merged;
    try {
      branches = await ref.read(gitReadOperationsProvider).getBranches(repo);
      main = await inspector.mainBranch(repo);
      merged = main == null
          ? const {}
          : await inspector.mergedBranches(repo, main);
    } on Object catch (e) {
      feedback.showActionFailure(errorSentence(e));
      return;
    }
    final offered = [
      for (final branch in branches)
        if (!branch.isRemote &&
            !branch.isCurrent &&
            branch.name != main?.name &&
            merged.contains(branch.name) &&
            !pinned.contains(branch.fullName))
          branch,
    ];
    if (offered.isEmpty) {
      feedback.showActionFailure(
        'No merged branch to delete. The current, the default and the pinned '
        'ones are left out.',
        label: 'Delete merged branches',
      );
      return;
    }
    if (!context.mounted) return;
    await DeleteBranchesDialog.show(
      context,
      repo: repo,
      branches: offered,
      allBranches: branches,
    );
  }

  Future<String?> _showBranchPickerDialog(
    BuildContext context, {
    required String title,
    required List<String> branches,
  }) async {
    if (branches.isEmpty) return null;
    return showDialog<String>(
      context: context,
      builder: (ctx) => BranchPickerDialog(title: title, branches: branches),
    );
  }
}
