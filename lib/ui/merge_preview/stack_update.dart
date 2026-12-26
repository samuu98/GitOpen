import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/toolbar/branch_picker_dialog.dart';

/// The branch whose stack the card on screen is about.
final openStackProvider = NotifierProvider.family<OpenStack, String?, RepoId>(
  OpenStack.new,
);

class OpenStack extends Notifier<String?> {
  OpenStack(this._repo);

  final RepoId _repo;

  @override
  String? build() {
    // There is room for one card.
    ref.listen(openPreviewProvider(_repo), (_, open) {
      if (open != null) state = null;
    });
    return null;
  }

  void open(String branch) {
    ref.read(openPreviewProvider(_repo).notifier).close();
    state = branch;
  }

  void close() => state = null;
}

/// The update of the stack a branch is in, worked out again whenever the
/// branches, their parents, the files or an operation in progress change.
final stackPreviewProvider = StreamProvider.autoDispose
    .family<StackPreview, (RepoLocation, String)>((ref, key) async* {
      final (repo, branch) = key;
      ref
        ..watch(branchParentsProvider(repo).select((parents) => parents.value))
        ..watch(
          localBranchesProvider(repo).select((branches) => branches.value),
        )
        ..watch(repoStatusProvider(repo).select((status) => status.value))
        ..watch(repoStateProvider(repo).select((state) => state.value));
      final reader = ref.watch(stackPreviewReaderProvider);
      final stacks = ref.watch(branchStacksProvider);
      final plan = await stacks.plan(repo, branch);
      yield* reader.foreseeStack(
        repo,
        plan,
        without: plan.hasDropped
            ? await stacks.plan(repo, branch, keepDropped: false)
            : null,
      );
    }, retry: (_, _) => null);

/// Opens the card about the stack [branch] is in, or the current one.
Future<void> openStackUpdate(
  WidgetRef ref,
  RepoLocation repo, {
  String? branch,
}) async {
  final asked =
      branch ??
      (await ref.read(
        localBranchesProvider(repo).future,
      )).where((b) => b.isCurrent).firstOrNull?.name;
  if (!ref.context.mounted || !isOnScreen(ref.context, repo)) return;
  if (asked == null) {
    ref
        .read(actionFeedbackProvider)
        .showActionFailure('No branch is checked out.');
    return;
  }
  if (!await showGraphForPreview(ref, repo)) return;
  ref.read(openStackProvider(repo.id).notifier).open(asked);
}

/// What the menu of the local [branch] offers about its stack.
List<AppMenuItem<String>> stackMenu(BranchParents parents, String branch) {
  final parent = parents[branch]?.name;
  return [
    if (parents.stackOf(branch) != null)
      AppMenuItem(
        value: 'stack_update',
        label: parent == null
            ? 'Update the branches on it…'
            : 'Update the stack…',
        icon: Icons.layers_outlined,
      ),
    AppMenuItem(
      value: 'stack_parent',
      label: parent == null ? 'Set parent…' : 'Change parent ($parent)…',
      icon: Icons.account_tree_outlined,
    ),
    if (parent != null)
      const AppMenuItem(
        value: 'stack_no_parent',
        label: 'Remove parent',
        icon: Icons.link_off,
      ),
  ];
}

/// Does what was [picked] from [stackMenu].
Future<void> runStackMenu(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo,
  String branch,
  String picked,
) async {
  final actions = ref.read(gitActionsControllerProvider);
  switch (picked) {
    case 'stack_update':
      await openStackUpdate(ref, repo, branch: branch);
    case 'stack_no_parent':
      await actions.setParent(repo, branch, null);
    case 'stack_parent':
      final locals = await ref.read(localBranchesProvider(repo).future);
      if (!context.mounted) return;
      final parents = await ref.read(branchParentsProvider(repo).future);
      if (!context.mounted) return;
      final parent = await showDialog<String>(
        context: context,
        builder: (_) => BranchPickerDialog(
          title: 'Parent of "$branch"',
          branches: [
            for (final local in locals)
              // One that stands on it would close a loop.
              if (!parents.standsOn(local.name, branch)) local.name,
          ],
        ),
      );
      if (parent == null || !context.mounted || !isOnScreen(context, repo)) {
        return;
      }
      await actions.setParent(repo, branch, parent);
  }
}

/// The names in one sentence, all of them.
String namesOf(List<String> names) => names.length < 2
    ? names.join()
    : '${names.take(names.length - 1).join(', ')} and ${names.last}';
