import 'package:gitopen/application/git/repo_overview_reader.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Answers what the window frame asks without a repository on disk.
class FakeRepoOverviewReader implements RepoOverviewReader {
  const FakeRepoOverviewReader({this.fetchedAt, this.step});

  final DateTime? fetchedAt;
  final OperationStep? step;

  @override
  Future<int> countCommits(
    RepoLocation repo, {
    required List<String> refs,
  }) async => 0;

  @override
  Future<DateTime?> lastFetch(RepoLocation repo) async => fetchedAt;

  @override
  Future<OperationStep?> operationStep(RepoLocation repo) async => step;
}
