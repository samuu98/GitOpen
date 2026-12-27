import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/remote_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/sidebar/branch_tree.dart';
import 'package:gitopen/ui/sidebar/branch_tree_view.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The "+" affordance in the header of the Remotes section.
class AddRemoteIconButton extends ConsumerWidget {
  const AddRemoteIconButton({
    required this.repo,
    required this.onChanged,
    super.key,
  });
  final RepoLocation repo;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref
        .watch(busyProvider)
        .isRunning('${repo.id.value}/remote-add');
    return AppIconButton(
      icon: Icons.add,
      tooltip: 'Add remote…',
      size: AppSpacing.of(context).compactControlHeight,
      onPressed: pending ? null : () => addRemote(context, ref, repo),
    );
  }
}

/// Inline call-to-action shown when the repository has no remotes yet.
class AddRemoteEmptyState extends ConsumerWidget {
  const AddRemoteEmptyState({
    required this.repo,
    required this.onChanged,
    super.key,
  });
  final RepoLocation repo;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref
        .watch(busyProvider)
        .isRunning('${repo.id.value}/remote-add');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppButton.secondary(
          onPressed: pending ? null : () => addRemote(context, ref, repo),
          icon: Icons.add,
          label: 'Add remote…',
          compact: true,
        ),
      ),
    );
  }
}

/// One remote with its collapsible branch tree and a fetch/edit/rename/remove
/// context menu. A sliver, as its branches are.
class RemoteGroup extends ConsumerStatefulWidget {
  const RemoteGroup({
    required this.remote,
    required this.repo,
    required this.onChanged,
    super.key,
    this.filter = '',
    this.firstFocus,
  });
  final Remote remote;
  final RepoLocation repo;
  final VoidCallback onChanged;

  /// The text the branches were filtered by: the remote is open then.
  final String filter;

  /// Goes to the first branch, or to the remote when it has none.
  final FocusNode? firstFocus;

  @override
  ConsumerState<RemoteGroup> createState() => _RemoteGroupState();
}

class _RemoteGroupState extends ConsumerState<RemoteGroup> {
  String get _key => '${widget.repo.id.value}/remote/${widget.remote.name}';

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final branchCount = widget.remote.branches.length;
    final busy = ref.watch(busyProvider);
    final pending = ['remote-remove:', 'remote-rename:', 'remote-url:'].any(
      (key) =>
          busy.isRunning('${widget.repo.id.value}/$key${widget.remote.name}'),
    );
    final open = isDrawerItemOpen(ref, _key) || widget.filter.isNotEmpty;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: SidebarRowSurface(
            focusNode: branchCount == 0 ? widget.firstFocus : null,
            tooltip: redactSecrets(widget.remote.url),
            semanticLabel: 'Remote ${widget.remote.name}',
            onTap: pending ? null : () => toggleDrawerItem(ref, _key),
            onSecondaryTapDown: pending
                ? null
                : (details) => _showMenu(context, ref, details.globalPosition),
            child: Padding(
              padding: const EdgeInsets.only(
                left: kSidebarRowGlyphIndent - 1,
                right: 6,
              ),
              child: Row(
                children: [
                  // Same glyph column + gap as a branch-tree folder, so the
                  // remote name lands in the shared label column and its
                  // branches nest exactly one step past it. (The cloud icon
                  // that used to sit between chevron and name pushed the
                  // label 17px right of every other level-1 row.)
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    size: kSidebarGlyphColumnWidth,
                    color: palette.fg3,
                  ),
                  const SizedBox(width: kSidebarGlyphGap),
                  Expanded(
                    child: Text(
                      widget.remote.name,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.of(
                        context,
                      ).body.copyWith(color: palette.fg2),
                    ),
                  ),
                  if (pending)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(
                      Icons.cloud_outlined,
                      size: AppSpacing.of(context).compactIconSize,
                      color: palette.fg3,
                    ),
                  if (branchCount > 0) ...[
                    const SizedBox(width: 6),
                    Text(
                      '$branchCount',
                      style: AppTypography.of(
                        context,
                      ).caption.copyWith(color: palette.fg2),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (open)
          BranchTreeView(
            // Remote branches are named "origin/main"; the header above
            // already says "origin", so strip it or the tree renders a second
            // "origin" folder underneath it.
            nodes: BranchTree.build(
              widget.remote.branches,
              stripPrefix: widget.remote.name,
            ),
            depth: 1,
            repo: widget.repo,
            filter: widget.filter,
            firstBranchFocus: widget.firstFocus,
          ),
      ],
    );
  }

  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    Offset globalPos,
  ) async {
    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPos,
      entries: const [
        AppMenuItem(
          value: 'fetch',
          label: 'Fetch',
          icon: Icons.cloud_download_outlined,
        ),
        AppMenuItem(value: 'edit_url', label: 'Edit URL…', icon: Icons.link),
        AppMenuItem(
          value: 'rename',
          label: 'Rename…',
          icon: Icons.drive_file_rename_outline,
        ),
        AppMenuDivider(),
        AppMenuItem(
          value: 'remove',
          label: 'Remove',
          icon: Icons.delete_outline,
          danger: true,
        ),
      ],
    );
    if (selected == null || !context.mounted) return;
    final write = ref.read(gitWriteOperationsProvider);
    final remote = widget.remote;
    final repo = widget.repo;

    switch (selected) {
      case 'fetch':
        await ref
            .read(gitActionsControllerProvider)
            .fetchRemote(context, repo, remote.name);

      case 'edit_url':
        final result = await RemoteDialog.showEditUrl(
          context,
          remote.name,
          splitUrlCredential(remote.url).url,
        );
        if (result == null || !context.mounted) return;
        await _runRemoteWrite(
          context,
          repo,
          'remote-url:${remote.name}',
          () => write.setRemoteUrl(repo, remote.name, result.url),
        );

      case 'rename':
        final result = await RemoteDialog.showRename(context, remote.name);
        if (result == null || !context.mounted) return;
        await _runRemoteWrite(
          context,
          repo,
          'remote-rename:${remote.name}',
          () => write.renameRemote(repo, remote.name, result.name),
        );

      case 'remove':
        final confirmed = await _confirmRemove();
        if (!confirmed || !context.mounted) return;
        await _runRemoteWrite(
          context,
          repo,
          'remote-remove:${remote.name}',
          () => write.removeRemote(repo, remote.name),
        );
    }
  }

  Future<bool> _confirmRemove() async {
    final Remote remote;
    final List<String> followers;
    final bool cut;
    try {
      final read = ref.read(gitReadOperationsProvider);
      final branches = read.getRemoteBranches(widget.repo)..ignore();
      final remotes = await read.getRemotes(widget.repo, branches: branches);
      cut = await branches is CutBranches;
      remote = remotes.firstWhere((r) => r.name == widget.remote.name);
      final names = [for (final remote in remotes) remote.name];
      followers = [
        for (final branch in await read.getLocalBranches(widget.repo))
          if (branch.upstreamFullName case final upstream?
              when remoteNameForBranch(
                    upstream.replaceFirst('refs/remotes/', ''),
                    names,
                  ) ==
                  remote.name)
            branch.name,
      ];
    } on Object catch (error) {
      if (mounted) {
        ref.read(actionFeedbackProvider).showActionFailure('$error');
      }
      return false;
    }
    if (!mounted) return false;
    final copies = switch (remote.branches.length) {
      _ when cut => ', and so do the copies here of its server branches',
      0 => '',
      1 => ', and so does the copy here of its 1 server branch',
      final count =>
        ', and so do the copies here of its $count server branches',
    };
    final lost = followers.isEmpty
        ? ''
        : 'These local branches follow a branch of it and lose that: '
              '${shortList(followers)}.\n\n';
    return ConfirmDialog.show(
      context,
      title: 'Remove remote?',
      body:
          '"${remote.name}" goes away with its settings$copies. The server '
          'does not change.\n\n${lost}This cannot be undone.',
      confirmLabel: 'Remove',
      dangerous: true,
    );
  }
}

Future<bool> addRemote(
  BuildContext context,
  WidgetRef? ref,
  RepoLocation repo, {
  bool forPush = false,
}) async {
  final result = await RemoteDialog.showAdd(
    context,
    reason: forPush
        ? 'Add a remote so GitOpen knows where to push this branch.'
        : null,
  );
  if (result == null || !context.mounted || !isOnScreen(context, repo)) {
    return false;
  }
  final write = ProviderScope.containerOf(
    ref?.context ?? context,
    listen: false,
  ).read(gitWriteOperationsProvider);
  return _runRemoteWrite(
    context,
    repo,
    'remote-add',
    () => write.addRemote(repo, result.name, result.url),
  );
}

Future<bool> _runRemoteWrite(
  BuildContext context,
  RepoLocation repo,
  String key,
  Future<GitResult<void>> Function() action,
) async {
  // The row can be gone when git is done.
  final container = ProviderScope.containerOf(context, listen: false);
  final accounts = container.read(authResolverProvider);
  final feedback = container.read(actionFeedbackProvider);
  final run = await container
      .read(actionRunnerProvider)
      .runAndRefresh(
        key: key,
        repo: repo,
        scopes: const {RefreshScope.sidebar, RefreshScope.status},
        action: action,
        failed: (result) => result is GitFailure<void>,
      );
  if (run.status
      case ActionRunStatus.succeeded || ActionRunStatus.refreshFailed) {
    accounts.clearCache(repo.id.value);
    container
      ..invalidate(githubSlugProvider(repo))
      ..invalidate(repoGitProfileProvider(repo));
    return true;
  }
  if (run.value case GitFailure<void>(:final message)) {
    feedback.showActionFailure(message, repo: repo);
  }
  return false;
}
