import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/commit_details_view.dart';
import 'package:gitopen/ui/bottom_panel/diff_view.dart';
import 'package:gitopen/ui/bottom_panel/file_tree_view.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class BottomPanel extends ConsumerStatefulWidget {
  const BottomPanel({required this.repo, super.key});
  final RepoLocation repo;

  @override
  ConsumerState<BottomPanel> createState() => _BottomPanelState();
}

class _BottomPanelState extends ConsumerState<BottomPanel> {
  @override
  Widget build(BuildContext context) {
    final sha = ref.watch(selectedCommitShaProvider);
    final tab = ref.watch(bottomPanelTabProvider);
    final palette = AppPalette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: Column(
        children: [
          _TabsBar(
            active: tab,
            onSelect: (v) =>
                ref.read(bottomPanelTabProvider.notifier).state = v,
          ),
          Expanded(child: _body(context, sha, tab)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, CommitSha? sha, String tab) {
    if (sha == null) {
      return const AppEmptyState(
        icon: Icons.commit,
        title: 'No commit selected',
        message: 'Select a commit to see its details, changes, and files.',
      );
    }
    switch (tab) {
      case 'commit':
        return CommitDetailsView(repo: widget.repo, sha: sha);
      case 'changes':
        return DiffView(repo: widget.repo, sha: sha);
      case 'files':
        return FileTreeViewWidget(repo: widget.repo, sha: sha);
    }
    return const SizedBox.shrink();
  }
}

class _TabsBar extends StatelessWidget {
  const _TabsBar({required this.active, required this.onSelect});
  final String active;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    color: AppPalette.of(context).bg2,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    alignment: Alignment.centerLeft,
    child: SegmentedChoice<String>.tabs(
      label: 'Selected commit',
      options: const {
        'commit': 'Commit',
        'changes': 'Changes',
        'files': 'File tree',
      },
      value: active,
      onChanged: onSelect,
    ),
  );
}
