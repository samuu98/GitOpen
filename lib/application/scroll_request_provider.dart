import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

/// Identity distinguishes successive requests even for the same commit.
final class ScrollRequest {
  ScrollRequest(this.repo, this.sha);
  final RepoId repo;
  final CommitSha sha;
}

final scrollRequestProvider = NotifierProvider<ScrollRequests, ScrollRequest?>(
  ScrollRequests.new,
);

class ScrollRequests extends Notifier<ScrollRequest?> {
  @override
  ScrollRequest? build() {
    ref.listen(activeWorkspaceIdProvider, (_, _) => clear());
    return null;
  }

  void show(RepoId repo, CommitSha sha) {
    final active = ref.read(activeWorkspaceIdProvider);
    if (active == null || active == repo) state = ScrollRequest(repo, sha);
  }

  void clear() => state = null;
}
