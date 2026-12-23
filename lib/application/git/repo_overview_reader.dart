import 'package:gitopen/domain/repositories/repo_location.dart';

/// How far an operation in progress has come, as git records it.
typedef OperationStep = ({int current, int total});

/// The few facts the window frame shows about a repository besides its status.
/// Every read leaves the repository as it is.
abstract interface class RepoOverviewReader {
  /// Commits reachable from [refs], or from every ref but the app's own when
  /// [refs] is empty.
  Future<int> countCommits(RepoLocation repo, {required List<String> refs});

  /// When the last fetch ended well, or null when there was none, or when the
  /// newest one failed.
  Future<DateTime?> lastFetch(RepoLocation repo);

  /// The step of a rebase in progress, or null when git records none.
  Future<OperationStep?> operationStep(RepoLocation repo);
}
