import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/github/github_models.dart';

/// Why a GitHub API call failed, so the panel can render the right inline
/// state (sign-in CTA, rate-limit notice, retry, ...).
enum GitHubApiErrorKind {
  auth,
  rateLimit,
  network,
  notFound,
  validation,
  conflict,
  mergeBlocked,
}

/// Typed failure surfaced by [GitHubApi] implementations. `toString` is safe
/// to show to the user as-is.
final class GitHubApiException implements Exception {
  const GitHubApiException(this.kind, this.message);
  final GitHubApiErrorKind kind;
  final String message;

  @override
  String toString() => message;
}

/// Read-only GitHub data the panel needs. Implementations throw
/// [GitHubApiException] (never transport exceptions) on failure.
abstract interface class GitHubApi {
  /// Open pull requests of [slug], most recently updated first.
  Future<List<PullRequestInfo>> listPullRequests(
    RepoSlug slug, {
    required String token,
  });

  /// Recent Actions workflow runs of [slug]; [branch] filters to runs whose
  /// head is that branch.
  Future<List<WorkflowRunInfo>> listWorkflowRuns(
    RepoSlug slug, {
    required String token,
    String? branch,
  });

  /// The jobs of workflow run [runId], each with its ordered steps.
  Future<List<WorkflowJob>> listWorkflowJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  });

  /// Re-runs all jobs of workflow run [runId].
  Future<void> rerunWorkflowRun(
    RepoSlug slug,
    int runId, {
    required String token,
  });

  /// Re-runs only the failed jobs of workflow run [runId].
  Future<void> rerunFailedJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  });

  /// Cancels the in-progress workflow run [runId].
  Future<void> cancelWorkflowRun(
    RepoSlug slug,
    int runId, {
    required String token,
  });

  /// The full plain-text log of job [jobId]. Follows GitHub's redirect to a
  /// signed URL, which the `Authorization` header must NOT be sent to. Only
  /// the end of a very large log is returned, after a note that says so. The
  /// download stops, and the future fails, when [cancelled] completes.
  Future<String> jobLogs(
    RepoSlug slug,
    int jobId, {
    required String token,
    Future<void>? cancelled,
  });

  /// Summary of the check runs and commit statuses of the commit [headSha] (a
  /// PR's head).
  Future<CheckSummary> prChecks(
    RepoSlug slug,
    String headSha, {
    required String token,
  });

  Future<PullRequestDetail> getPullRequest(
    RepoSlug slug,
    int number, {
    required String token,
  });

  /// The newest pull request that came from [branch] of [slug] itself, when it
  /// is merged; null when it is still open or there is none.
  Future<MergedPullRequest?> mergedPullRequestOf(
    RepoSlug slug,
    String branch, {
    required String token,
  });

  Future<List<PullRequestFile>> listPullRequestFiles(
    RepoSlug slug,
    int number, {
    required String token,
  });

  Future<List<PullRequestReview>> listPullRequestReviews(
    RepoSlug slug,
    int number, {
    required String token,
  });

  Future<List<PullRequestComment>> listPullRequestReviewComments(
    RepoSlug slug,
    int number, {
    required String token,
  });

  Future<List<IssueCommentInfo>> listPullRequestIssueComments(
    RepoSlug slug,
    int number, {
    required String token,
  });

  Future<PullRequestDetail> createPullRequest(
    RepoSlug slug,
    CreatePullRequestRequest request, {
    required String token,
  });

  Future<PullRequestDetail> updatePullRequest(
    RepoSlug slug,
    int number,
    UpdatePullRequestRequest request, {
    required String token,
  });

  Future<PullRequestDetail> markPullRequestReadyForReview(
    RepoSlug slug,
    int number, {
    required String token,
  });

  Future<void> mergePullRequest(
    RepoSlug slug,
    int number,
    MergePullRequestRequest request, {
    required String token,
  });

  Future<IssueCommentInfo> createIssueComment(
    RepoSlug slug,
    int number,
    String body, {
    required String token,
  });

  Future<PullRequestReview> createReview(
    RepoSlug slug,
    int number,
    SubmitReviewRequest request, {
    required String token,
  });

  Future<PullRequestComment> createReviewCommentReply(
    RepoSlug slug,
    int number,
    int commentId,
    String body, {
    required String token,
  });

  /// The review threads of a pull request with their comments. When GitHub
  /// limits the requests half way, the threads read so far, with the gap named.
  Future<ReviewThreads> listReviewThreads(
    RepoSlug slug,
    int number, {
    required String token,
  });

  /// The latest reviews and comments of the account on the pull request itself,
  /// to know whether one that was never answered went through.
  Future<List<OwnPost>> listOwnPosts(
    RepoSlug slug,
    int number, {
    required String token,
  });

  Future<void> replyToReviewThread(
    String threadId,
    String body, {
    required String token,
  });

  Future<void> setReviewThreadResolved(
    String threadId, {
    required bool resolved,
    required String token,
  });

  /// Opens a thread on [anchor] in the diff of [commitSha], or on the whole
  /// file without one.
  Future<void> createReviewComment(
    RepoSlug slug,
    int number,
    String body, {
    required String commitSha,
    required String path,
    required DiffAnchor? anchor,
    required String token,
  });

  /// How many pull requests of [slug] are open, in one request.
  Future<int> countOpenPullRequests(RepoSlug slug, {required String token});
}

/// The token usable for the GitHub REST API carried by [spec], or null when
/// the credential has no API-compatible token (ssh, basic, system default).
String? githubTokenOf(AuthSpec? spec) => switch (spec) {
  AuthGitHubOauth(:final accessToken) => accessToken,
  AuthHttpsPat(:final token) => token,
  _ => null,
};
