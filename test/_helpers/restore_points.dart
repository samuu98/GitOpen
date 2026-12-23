import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Saves nothing, and records which actions asked for a restore point.
class FakeRestorePoints implements RestorePoints {
  /// Files reported as too large until the caller accepts them.
  List<String> uncovered = const [];
  final List<String> actions = [];
  int completed = 0;

  @override
  Future<GitResult<RestoreCapture>> capture(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes, {
    List<String> acceptUncovered = const [],
  }) async {
    if (!acceptUncovered.toSet().containsAll(uncovered)) {
      return GitSuccess(RestoreCapture.refused(uncovered));
    }
    actions.add(action);
    return const GitSuccess(RestoreCapture.saved('point'));
  }

  @override
  Future<void> log(
    RepoLocation repo,
    String id,
    String step, {
    required bool done,
  }) async {}

  @override
  Future<void> complete(RepoLocation repo, String id) async => completed++;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// A repository without servers where a deletion loses [lost] commits.
mixin NoServers implements BranchDeletionInspector {
  int get lost => 0;

  @override
  Future<List<String>> remotes(RepoLocation repo) async => const ['origin'];

  @override
  Future<RepositoryTips> readTips(RepoLocation repo) async =>
      const RepositoryTips();

  @override
  Future<ServerBranchStatus> inspectServer(
    RepoLocation repo,
    String remoteRef,
    RepositoryTips tips,
  ) async => const ServerBranchStatus(exists: true, sha: 'server');

  @override
  Future<int> countCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) async => lost;
}
