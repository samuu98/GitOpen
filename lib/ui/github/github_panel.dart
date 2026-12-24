import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/github/actions_tab.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_tabs_bar.dart';
import 'package:gitopen/ui/github/pull_requests_tab.dart';

class GitHubPanel extends ConsumerStatefulWidget {
  const GitHubPanel({required this.repo, super.key});

  final RepoLocation repo;

  @override
  ConsumerState<GitHubPanel> createState() => _GitHubPanelState();
}

class _GitHubPanelState extends ConsumerState<GitHubPanel> {
  String _tab = 'prs';

  @override
  Widget build(BuildContext context) {
    final slug = ref.watch(githubSlugProvider(widget.repo)).value;
    if (slug == null) {
      return const AppEmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Not a GitHub repository',
      );
    }
    final profileAsync = ref.watch(repoActiveProfileProvider(widget.repo));
    if (profileAsync.isLoading) {
      return const SkeletonHandoff(skeleton: SkeletonList(), child: null);
    }
    final token = githubTokenOf(profileAsync.value?.spec);
    if (token == null) return GitHubSignInCta(repo: widget.repo);
    return Column(
      children: [
        GitHubTabsBar(active: _tab, onSelect: (v) => setState(() => _tab = v)),
        Expanded(
          child: _tab == 'prs'
              ? PullRequestsTab(repo: widget.repo, slug: slug, token: token)
              : GitHubActionsTab(repo: widget.repo, slug: slug, token: token),
        ),
      ],
    );
  }
}
