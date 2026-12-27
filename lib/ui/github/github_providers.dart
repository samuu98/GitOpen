import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

typedef GitHubApiKey = ({RepoSlug slug, String token});
typedef GitHubPrKey = ({RepoSlug slug, String token, int number});

/// A lost connection is worth another try by itself; a refusal is not, and
/// least of all when GitHub limits the requests.
Duration? _retry(int count, Object error) =>
    error is GitHubApiException && error.kind == GitHubApiErrorKind.network
    ? ProviderContainer.defaultRetry(count, error)
    : null;

final githubPullRequestsProvider = FutureProvider.family
    .autoDispose<List<PullRequestInfo>, GitHubApiKey>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listPullRequests(key.slug, token: key.token),
      retry: _retry,
    );

final githubPullRequestDetailProvider = FutureProvider.family
    .autoDispose<PullRequestDetail, GitHubPrKey>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .getPullRequest(key.slug, key.number, token: key.token),
      retry: _retry,
    );

/// The changed files, and the head commit they are the changes of.
typedef PullRequestFiles = ({String headSha, List<PullRequestFile> files});

/// Read again when the pull request has another head. GitHub does not say what
/// head it answers for, so the head is the same before and after.
final githubPullRequestFilesProvider = FutureProvider.family
    .autoDispose<PullRequestFiles, GitHubPrKey>(
      (ref, key) async {
        final api = ref.watch(gitHubApiProvider);
        final detail = githubPullRequestDetailProvider(key);
        var headSha = await ref.watch(
          detail.selectAsync((detail) => detail.headSha),
        );
        while (true) {
          final files = await api.listPullRequestFiles(
            key.slug,
            key.number,
            token: key.token,
          );
          final now = await api.getPullRequest(
            key.slug,
            key.number,
            token: key.token,
          );
          if (now.headSha == headSha || !ref.mounted) {
            return (headSha: headSha, files: files);
          }
          headSha = now.headSha;
          ref.invalidate(detail);
        }
      },
      retry: _retry,
    );

final githubPullRequestReviewsProvider = FutureProvider.family
    .autoDispose<List<PullRequestReview>, GitHubPrKey>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listPullRequestReviews(key.slug, key.number, token: key.token),
      retry: _retry,
    );

final githubPullRequestCommentsProvider = FutureProvider.family
    .autoDispose<List<PullRequestComment>, GitHubPrKey>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listPullRequestReviewComments(
            key.slug,
            key.number,
            token: key.token,
          ),
      retry: _retry,
    );

final githubIssueCommentsProvider = FutureProvider.family
    .autoDispose<List<IssueCommentInfo>, GitHubPrKey>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listPullRequestIssueComments(key.slug, key.number, token: key.token),
      retry: _retry,
    );

final githubWorkflowRunsProvider = FutureProvider.family
    .autoDispose<
      List<WorkflowRunInfo>,
      ({RepoSlug slug, String token, String? branch})
    >(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listWorkflowRuns(key.slug, token: key.token, branch: key.branch),
      retry: _retry,
    );

final githubWorkflowJobsProvider = FutureProvider.family
    .autoDispose<List<WorkflowJob>, ({RepoSlug slug, String token, int runId})>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listWorkflowJobs(key.slug, key.runId, token: key.token),
      retry: _retry,
    );

final githubChecksProvider = FutureProvider.family
    .autoDispose<CheckSummary, ({RepoSlug slug, String token, String sha})>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .prChecks(key.slug, key.sha, token: key.token),
      retry: _retry,
    );

/// Not tried again by itself: whoever sends a comment waits for it.
final githubReviewThreadsProvider = FutureProvider.family
    .autoDispose<ReviewThreads, GitHubPrKey>(
      (ref, key) => ref
          .watch(gitHubApiProvider)
          .listReviewThreads(key.slug, key.number, token: key.token),
      retry: (_, _) => null,
    );

/// Keep the merge button and its confirmation in step as reads complete.
List<String> mergeWarnings(WidgetRef ref, GitHubPrKey pull, String sha) {
  final threads = ref.watch(githubReviewThreadsProvider(pull));
  final checks = sha.isEmpty
      ? null
      : ref.watch(
          githubChecksProvider((slug: pull.slug, token: pull.token, sha: sha)),
        );
  final open = threads.value?.threads.where((t) => !t.isResolved).length;
  final summary = checks?.value;
  final failed = summary?.failed ?? 0;
  final running = summary?.pending ?? 0;
  return [
    if (failed > 0) '$failed ${failed == 1 ? 'check' : 'checks'} failed.',
    if (running > 0)
      '$running ${running == 1 ? 'check is' : 'checks are'} running.',
    if (checks?.isLoading ?? false)
      'Reading checks…'
    else if (summary == null ||
        checks!.hasError ||
        (summary.total > 0 && summary.state == CheckState.none))
      'Checks are unknown.',
    if (open != null && open > 0)
      '$open ${open == 1 ? 'discussion is' : 'discussions are'} open.',
    if (threads.isLoading)
      'Reading discussions…'
    else if (threads.hasError || threads.value?.gap != null)
      'Some discussions may be missing.',
  ];
}

/// How many pull requests are open, or null without a GitHub repository or an
/// account. Read once, and again after a fetch.
final githubOpenPullsProvider = FutureProvider.family<int?, RepoLocation>(
  (ref, repo) async {
    final slug = await ref.watch(githubSlugProvider(repo).future);
    if (slug == null) return null;
    final profile = await ref.watch(repoActiveProfileProvider(repo).future);
    final token = githubTokenOf(profile?.spec);
    if (token == null) return null;
    try {
      await ref.watch(lastFetchProvider(repo).selectAsync((at) => at));
    } on Object {
      // Without the date of the last fetch, the number is still of now.
    }
    return ref
        .watch(gitHubApiProvider)
        .countOpenPullRequests(
          slug,
          token: token,
        );
  },
  retry: (_, _) => null,
);
