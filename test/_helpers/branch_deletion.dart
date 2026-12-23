import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The request a dialog makes for [name] as it is now.
Future<BranchDeleteRequest> requestFor(
  BranchDeletionFlow flow,
  RepoLocation repo,
  String name, {
  bool remote = false,
  bool forceBranch = false,
  bool removeWorktree = false,
  bool forceWorktree = false,
}) async {
  final tips = await flow.inspector.readTips(repo);
  final status = remote ? null : await flow.inspector.inspect(repo, name);
  final sha = remote
      ? (await flow.inspector.inspectServer(repo, name, tips)).sha
      : status!.sha;
  BranchDeleteRequest request(int lost) => BranchDeleteRequest(
    name,
    sha: sha,
    remote: remote,
    worktree: status?.worktree,
    lostCommits: lost,
    forceBranch: forceBranch,
    removeWorktree: removeWorktree,
    forceWorktree: forceWorktree,
  );
  return request(await flow.lostCommits(repo, tips, [request(0)]));
}
