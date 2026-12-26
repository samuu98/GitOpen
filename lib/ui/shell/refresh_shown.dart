import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/github/github_providers.dart';

/// Reads [repo] again, whatever the watcher saw of it. GitHub is asked again
/// only from its own view.
void refreshShown(WidgetRef ref, RepoLocation repo) {
  // The origin can have changed in a terminal.
  ref.read(authResolverProvider).clearCache(repo.id.value);
  ref
    ..invalidate(githubSlugProvider(repo))
    ..invalidate(repoGitProfileProvider(repo))
    ..invalidate(gitReadOperationsProvider)
    ..invalidate(repoStateProvider(repo))
    ..invalidate(gitLfsStatusProvider(repo))
    ..invalidate(gitLfsTrackedPatternsProvider(repo))
    ..invalidate(gitLfsFilesProvider(repo));
  if (ref.read(mainViewProvider) != MainView.github) return;
  ref
    ..invalidate(githubOpenPullsProvider(repo))
    ..invalidate(githubPullRequestsProvider)
    ..invalidate(githubPullRequestDetailProvider)
    ..invalidate(githubPullRequestFilesProvider)
    ..invalidate(githubReviewThreadsProvider)
    ..invalidate(githubChecksProvider)
    ..invalidate(githubWorkflowRunsProvider)
    ..invalidate(githubWorkflowJobsProvider);
}
