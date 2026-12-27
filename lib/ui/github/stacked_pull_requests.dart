import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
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

  /// The name there of each branch here that the server has.
  Map<String, String> names,
});

final serverStacksProvider = Provider.autoDispose
    .family<ServerStacks, RepoLocation>((ref, repo) {
      final parents = ref.watch(branchParentsProvider(repo)).value;
      final branches = ref.watch(branchesProvider(repo)).value;
      if (parents == null || branches == null) {
        return (heads: const {}, trunks: const {}, names: const {});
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
        names: {
          for (final branch in branches)
            if (!branch.isRemote) branch.name: ?onServer(branch.name),
        },
      );
    });

/// What the form of a new pull request starts from.
typedef PullRequestProposal = ({String? head, String base, String title});

/// The current branch into the one it stands on, or into the default one of
/// the server. A local branch has no remote commits to suggest a title from.
final pullRequestProposalProvider = FutureProvider.autoDispose
    .family<PullRequestProposal, RepoLocation>((ref, repo) async {
      final git = ref.watch(gitReadOperationsProvider);
      final (:heads, trunks: _, :names) = ref.watch(serverStacksProvider(repo));
      final (current, branches, origin) = await (
        ref.watch(repoStatusProvider(repo).selectAsync((s) => s.currentBranch)),
        ref.watch(branchesProvider(repo).future),
        git.getDefaultBranch(repo, 'origin'),
      ).wait;
      final there = {
        for (final branch in branches)
          if (branch.isRemote) branch.name,
      };
      final base =
          origin ??
          (!there.contains('origin/main') && there.contains('origin/master')
              ? 'master'
              : 'main');
      final head = names[current] ?? current;
      if (head == null || head.isEmpty || current == base || head == base) {
        return (head: null, base: base, title: '');
      }
      if (!there.contains('origin/$head')) {
        return (head: head, base: base, title: '');
      }
      final into = heads[head]?.base ?? base;
      final commits = there.contains('origin/$into')
          ? await git
                .getCommits(
                  repo,
                  CommitQuery(
                    refs: [
                      'refs/remotes/origin/$head',
                      '^refs/remotes/origin/$into',
                    ],
                    take: 2,
                  ),
                )
                .toList()
          : const <CommitInfo>[];
      return (
        head: head,
        base: base,
        title: commits.length == 1 ? commits.single.summary : _inWords(head),
      );
    }, retry: (_, _) => null);

/// `feature/wind-rose` as a title: "Wind rose".
String _inWords(String branch) {
  final words = branch
      .substring(branch.lastIndexOf('/') + 1)
      .replaceAll(RegExp('[-_]+'), ' ')
      .trim();
  return words.isEmpty ? '' : words[0].toUpperCase() + words.substring(1);
}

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
      final (:heads, :trunks, names: _) = ref.watch(
        serverStacksProvider(key.repo),
      );
      if (!heads.containsKey(key.head) || trunks.contains(key.base)) {
        return null;
      }
      return ref
          .watch(gitHubApiProvider)
          .mergedPullRequestOf(key.slug, key.base, token: key.token);
    }, retry: (_, _) => null);
