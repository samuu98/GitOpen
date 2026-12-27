import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Preflight and guarded stash application shared by every stash entry point.
abstract interface class StashSafetyOperations {
  Future<GitResult<List<String>>> overlap(RepoLocation repo, Stash stash);

  Future<GitResult<StashRestoreResult>> applyPreservingLocal(
    RepoLocation repo,
    Stash stash, {
    required bool pop,
  });
}

final class StashRestoreResult {
  const StashRestoreResult({this.conflicts = const [], this.localStash});

  final List<String> conflicts;
  bool get hasConflict => conflicts.isNotEmpty;
  final String? localStash;
}
