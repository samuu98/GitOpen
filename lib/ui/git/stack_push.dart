import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The branches the last updates of stacks moved and where they put them,
/// parents first, until the person pushes them or says no.
final movedBranchesProvider = StateProvider.family<Map<String, String>, RepoId>(
  (_, _) => const {},
);

/// A moved branch to push, with the commits the server has and it does not
/// know.
typedef StackPush = ({ForcePushTarget target, UnknownCommits? unknown});

/// Those among them that the server does not have as they are now. A branch
/// that is not on the server, or that moved again, is not offered.
final stackPushProvider = FutureProvider.autoDispose
    .family<List<StackPush>, RepoLocation>((ref, repo) async {
      final moved = ref.watch(movedBranchesProvider(repo.id));
      if (moved.isEmpty) return const [];
      final service = ref.watch(gitActionsServiceProvider);
      final branches = await ref.watch(branchesProvider(repo).future);
      final write = ref.watch(gitWriteOperationsProvider);
      final targets = <StackPush>[];
      for (final MapEntry(key: name, value: tip) in moved.entries) {
        final isThere = branches.any(
          (b) => !b.isRemote && b.name == name && b.tipSha?.value == tip,
        );
        if (!isThere) continue;
        if (await service.resolveForcePush(repo, branch: name) case GitSuccess(
          value: final target,
        ) when target.expected != null && target.expected != tip) {
          // Asked again before the push, whatever is known now.
          final unknown = switch (await write.checkForcePush(repo, target)) {
            GitSuccess(:final value) => value,
            GitFailure() => null,
          };
          targets.add((target: target, unknown: unknown));
        }
      }
      return targets;
    });
