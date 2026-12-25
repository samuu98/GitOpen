import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// What a branch stands on, and the name that has on the server when it is
/// there.
typedef StackedHead = ({String parent, String? base});

/// The stacks of a repository by the names its branches have on `origin`,
/// where the pull requests are.
typedef ServerStacks = ({
  Map<String, StackedHead> heads,

  /// The branches at the bottom of a stack.
  Set<String> trunks,
});

final serverStacksProvider = Provider.autoDispose
    .family<ServerStacks, RepoLocation>((ref, repo) {
      final parents = ref.watch(branchParentsProvider(repo)).value;
      final branches = ref.watch(branchesProvider(repo)).value;
      if (parents == null || branches == null) {
        return (heads: const {}, trunks: const {});
      }
      const prefix = 'refs/remotes/origin/';
      final there = {
        for (final branch in branches)
          if (branch.fullName.startsWith(prefix)) branch.fullName,
      };
      final upstreams = {
        for (final branch in branches)
          if (!branch.isRemote) branch.name: branch.upstreamFullName,
      };
      String? onServer(String name) => [
        upstreams[name],
        '$prefix$name',
      ].nonNulls.where(there.contains).firstOrNull?.substring(prefix.length);
      return (
        heads: {
          for (final child in parents.children)
            onServer(child) ?? child: (
              parent: parents[child]!.name,
              base: onServer(parents[child]!.name),
            ),
        },
        trunks: {
          for (final child in parents.children)
            if (parents[parents[child]!.name] == null)
              onServer(parents[child]!.name) ?? parents[child]!.name,
        },
      );
    });

typedef StackedPullKey = ({
  RepoLocation repo,
  RepoSlug slug,
  String token,
  String head,
  String base,
});

/// The merged pull request of the branch another one still goes into, which
/// can then go where that one went. GitHub is asked only for a branch that is
/// stacked here.
final mergedParentProvider = FutureProvider.family
    .autoDispose<MergedPullRequest?, StackedPullKey>((ref, key) async {
      final (:heads, :trunks) = ref.watch(serverStacksProvider(key.repo));
      if (!heads.containsKey(key.head) || trunks.contains(key.base)) {
        return null;
      }
      return ref
          .watch(gitHubApiProvider)
          .mergedPullRequestOf(key.slug, key.base, token: key.token);
    }, retry: (_, _) => null);
