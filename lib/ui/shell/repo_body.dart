import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/detached_head_banner.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/conflicts/operation_banner.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/file_history/file_history_view.dart';
import 'package:gitopen/ui/github/github_panel.dart';
import 'package:gitopen/ui/lfs/lfs_panel.dart';
import 'package:gitopen/ui/operations/activity_panel.dart';
import 'package:gitopen/ui/recover/recover_view.dart';
import 'package:gitopen/ui/repositories/repositories_page.dart';
import 'package:gitopen/ui/shell/returned_message.dart';
import 'package:gitopen/ui/working_copy/working_copy_panel.dart';

/// The main repo content area shown once a workspace is active and the
/// settings page is closed.
class RepoBody extends ConsumerWidget {
  const RepoBody({required this.repo, super.key});

  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(mainSectionProvider);
    final request = ref.watch(mainViewProvider) == MainView.fileHistory
        ? ref.watch(fileHistoryRequestProvider)
        : null;
    final history = request?.repo == repo ? request : null;
    // The conflict panel takes over while a file is in conflict, whatever
    // left it there. An operation without conflicts keeps the normal views,
    // under a banner.
    final hasConflict =
        ref.watch(repoStatusProvider(repo)).value?.hasConflicts ?? false;
    final searching = !ref.watch(commitSearchProvider(repo.id)).isEmpty;
    return Column(
      children: [
        // A rebase detaches HEAD by itself, and puts the branch back.
        if (ref.watch(repoStateProvider(repo)).value != InProgressOp.rebase)
          DetachedHeadBanner(repo: repo),
        OperationBanner(repo: repo),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // The section stays as it was, for when the history closes. No
              // TickerMode around it: that pauses its providers, and actions
              // read them again meanwhile.
              Offstage(
                offstage: history != null,
                child: ExcludeFocus(
                  excluding: history != null,
                  child: switch (view) {
                    MainView.changes when hasConflict =>
                      ConflictResolutionPanel(
                        repo: repo,
                      ),
                    // A search must show its results, whatever is in
                    // progress.
                    MainView.graph when hasConflict && !searching =>
                      ConflictResolutionPanel(repo: repo),
                    MainView.changes => ReturnedMessageScope(
                      repo: repo,
                      child: WorkingCopyPanel(repo: repo),
                    ),
                    MainView.github => GitHubPanel(repo: repo),
                    MainView.lfs => LfsPanel(repo: repo),
                    MainView.activity => const ActivityPanel(),
                    MainView.repositories => const RepositoriesPage(),
                    MainView.recover => RecoverView(
                      key: ValueKey(repo.id),
                      repo: repo,
                    ),
                    MainView.graph || MainView.fileHistory => CommitGraphPanel(
                      key: ValueKey(repo.id),
                      repo: repo,
                    ),
                  },
                ),
              ),
              if (history != null) FileHistoryView(request: history),
            ],
          ),
        ),
      ],
    );
  }
}
