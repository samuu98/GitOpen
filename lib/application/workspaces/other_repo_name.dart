import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:path/path.dart' as p;

/// What to call a repository that is not the open one, with its folder when
/// another one has the same name. Null for the open one.
final otherRepoNameProvider = Provider.autoDispose
    .family<String?, RepoLocation>((ref, repo) {
      if (repo.id == ref.watch(activeWorkspaceIdProvider)) return null;
      final known = [
        for (final workspace in ref.watch(workspaceManagerProvider))
          workspace.location,
        for (final op in ref.watch(operationsProvider)) ?op.repo,
      ];
      final shared = known.any(
        (other) =>
            other.displayName.toLowerCase() == repo.displayName.toLowerCase() &&
            !p.equals(other.path, repo.path),
      );
      return shared
          ? '${repo.displayName}, in ${p.dirname(repo.path)}'
          : repo.displayName;
    });
