import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/github/github_models.dart';

import 'fake_review_api.dart';

/// The account the invented repository of [StackPulls] is read with.
const stackAccount = AuthProfile(
  id: 'p1',
  host: 'github.com',
  username: 'niccolo',
  spec: AuthGitHubOauth('invented'),
);

/// The pull request of `feature/alerts`, which goes into the branch it stands
/// on.
class StackPulls extends FakeReviewApi {
  static const title = 'Warn when the wind picks up';

  /// What became of the pull request of the branch below, by branch.
  Map<String, MergedPullRequest> merged = {};
  final List<String> asked = [];
  final List<UpdatePullRequestRequest> updated = [];
  final List<CreatePullRequestRequest> created = [];
  String base = 'feature/wind-rose';

  @override
  Future<int> countOpenPullRequests(
    RepoSlug slug, {
    required String token,
  }) async => 1;

  @override
  Future<List<PullRequestInfo>> listPullRequests(
    RepoSlug slug, {
    required String token,
  }) async => [
    PullRequestInfo(
      number: 42,
      title: title,
      author: 'niccolo',
      isDraft: false,
      headRef: 'feature/alerts',
      headSha: 'sha42',
      htmlUrl: 'https://github.com/meridian/station/pull/42',
      updatedAt: DateTime.now(),
    ),
  ];

  @override
  Future<CheckSummary> prChecks(
    RepoSlug slug,
    String headSha, {
    required String token,
  }) async => const CheckSummary(total: 3, succeeded: 3, failed: 0, pending: 0);

  @override
  Future<PullRequestDetail> getPullRequest(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => PullRequestDetail(
    number: number,
    nodeId: 'PR_$number',
    title: title,
    body: 'Tells when the wind goes over the limit of the station.',
    author: 'niccolo',
    state: 'open',
    isDraft: false,
    mergeable: true,
    mergeStateStatus: 'clean',
    baseRef: base,
    headRef: 'feature/alerts',
    headSha: 'sha42',
    htmlUrl: 'https://github.com/meridian/station/pull/$number',
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );

  @override
  Future<MergedPullRequest?> mergedPullRequestOf(
    RepoSlug slug,
    String branch, {
    required String token,
  }) async {
    asked.add(branch);
    return merged[branch];
  }

  @override
  Future<PullRequestDetail> updatePullRequest(
    RepoSlug slug,
    int number,
    UpdatePullRequestRequest request, {
    required String token,
  }) {
    updated.add(request);
    base = request.base ?? base;
    return getPullRequest(slug, number, token: token);
  }

  @override
  Future<PullRequestDetail> createPullRequest(
    RepoSlug slug,
    CreatePullRequestRequest request, {
    required String token,
  }) {
    created.add(request);
    return getPullRequest(slug, 43, token: token);
  }
}
