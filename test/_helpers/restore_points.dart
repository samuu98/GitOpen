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

  /// The point of the operation in progress, until [settle].
  RestorePoint? open;
  int settled = 0;

  @override
  Future<RestorePoint?> waiting(RepoLocation repo) async => open;

  @override
  Future<void> settle(RepoLocation repo, {bool stepped = false}) async =>
      settled++;

  /// What [list], [restore] and [recover] answer.
  Future<GitResult<List<RestorePoint>>> Function() onList = () async =>
      const GitSuccess([]);
  Future<GitResult<String>> Function() onRestore = () async =>
      const GitSuccess('undo');
  Future<GitResult<RecoveredData>> Function() onRecover = () async =>
      const GitSuccess(RecoveredData(branches: []));

  /// Ids restored, and ids copied with the folder they went to.
  final List<String> restored = [];
  final List<(String, String)> recovered = [];

  @override
  Future<GitResult<List<RestorePoint>>> list(RepoLocation repo) => onList();

  @override
  Future<GitResult<String>> restore(RepoLocation repo, String id) {
    restored.add(id);
    return onRestore();
  }

  @override
  Future<GitResult<RecoveredData>> recover(
    RepoLocation repo,
    String id,
    String folder,
  ) {
    recovered.add((id, folder));
    return onRecover();
  }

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

  @override
  Future<Set<String>> listCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) async => {
    for (var i = await countCommits(repo, from, survivors); i > 0; i--)
      '${from.single}~$i',
  };

  @override
  Future<Set<String>> tipsHolding(
    RepoLocation repo,
    String sha,
    Set<String> tips,
  ) async => tips;

  @override
  Future<MainBranch?> mainBranch(RepoLocation repo) async =>
      const MainBranch('main', tips: {'main'});

  @override
  Future<Set<String>> mergedBranches(
    RepoLocation repo,
    MainBranch main,
  ) async => const {};
}
