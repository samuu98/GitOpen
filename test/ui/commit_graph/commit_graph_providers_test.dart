import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/graph_pages.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';

const _repo = RepoLocation(RepoId('r'), '/r', 'r');

CommitInfo _commit(String letter, List<String> parents) {
  final author = CommitSignature('Ada', 'ada@x.io', DateTime(2026));
  return CommitInfo(
    sha: CommitSha(letter * 40),
    parentShas: [for (final p in parents) CommitSha(p * 40)],
    author: author,
    committer: author,
    summary: letter,
    message: letter,
  );
}

/// A merge of two branches; a search finds commits with gaps between them.
class _Git implements GitReadOperations {
  _Git({required this.detached});

  final bool detached;
  Future<List<Tag>>? tags;
  CommitQuery? lastQuery;

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) {
    lastQuery = query;
    return Stream.fromIterable(
      query.grep == null
          ? [
              _commit('a', ['b', 'c']),
              _commit('c', ['d']),
              _commit('b', ['d']),
              _commit('d', []),
            ]
          : [
              _commit('c', ['e']),
              _commit('b', ['f']),
              _commit('d', []),
            ],
    );
  }

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async => [
    Branch(
      name: 'main',
      fullName: 'refs/heads/main',
      isRemote: false,
      isCurrent: !detached,
      ahead: 0,
      behind: 0,
      tipSha: CommitSha('a' * 40),
    ),
  ];

  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) async => [];

  @override
  Future<Map<String, ({int ahead, int behind})>> localBranchDivergence(
    RepoLocation repo,
  ) async => {};

  @override
  Future<List<Tag>> getTags(RepoLocation repo) async => tags ?? <Tag>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<GraphData> _load({bool detached = false, String search = ''}) async {
  final container = ProviderContainer(
    overrides: [
      gitReadOperationsProvider.overrideWithValue(_Git(detached: detached)),
    ],
  );
  addTearDown(container.dispose);
  container.read(commitSearchTextProvider(_repo.id).notifier).state = search;
  container.listen(commitGraphDataProvider(_repo), (_, _) {});
  return container.read(commitGraphDataProvider(_repo).future);
}

void main() {
  test('counts the remaining hits on the same tips and search', () async {
    final git = _Git(detached: false);
    final container = ProviderContainer(
      overrides: [gitReadOperationsProvider.overrideWithValue(git)],
    );
    addTearDown(container.dispose);
    final query = GraphQuery(['a' * 40], CommitSearch.parse('wind'));
    final count = await container.read(
      searchCountProvider((_repo, query)).future,
    );
    expect(count, graphPageSize + 3);
    expect(git.lastQuery?.skip, graphPageSize);
    expect(git.lastQuery?.refs, query.tips);
    expect(git.lastQuery?.grep, 'wind');
    expect(git.lastQuery?.take, searchCountLimit);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('late tags from the previous search leave the results alone', () async {
    final old = Completer<List<Tag>>();
    final git = _Git(detached: false)..tags = old.future;
    final container = ProviderContainer(
      overrides: [gitReadOperationsProvider.overrideWithValue(git)],
    );
    addTearDown(container.dispose);
    final graph = commitGraphDataProvider(_repo);
    container.listen(graph, (_, _) {});
    await pumpEventQueue();
    git.tags = null;
    container.read(commitSearchTextProvider(_repo.id).notifier).state = 'c';
    final found = await container.read(graph.future);
    expect(found.nodes, hasLength(3));
    old.complete([]);
    await pumpEventQueue();
    expect(container.read(lastGraphProvider(_repo)).data, same(found));
    expect(container.read(graphPagesProvider(_repo)).nodes, found.nodes);
  });

  test('a search gives stops on one line, joined by nothing', () async {
    final whole = await _load();
    expect(whole.maxLane, 1);
    expect(whole.nodes.first.bottomSegments, isNotEmpty);

    final found = await _load(search: 'station');
    expect(found.nodes, hasLength(3));
    expect(found.maxLane, 0);
    for (final node in found.nodes) {
      expect(node.lane, 0);
      expect(node.topSegments, isEmpty);
      expect(node.bottomSegments, isEmpty);
    }
  });

  test('the head is the tip of the current branch', () async {
    expect((await _load()).headSha, CommitSha('a' * 40));
    final detached = await _load(detached: true);
    expect(detached.isDetached, isTrue);
    expect(detached.headSha, isNull);
  });

  test('graph timeout cancels the git log stream', () async {
    var cancelled = false;
    final controller = StreamController<CommitInfo>(
      onCancel: () => cancelled = true,
    );

    await expectLater(
      collectGraphCommits(controller.stream, const Duration(milliseconds: 20)),
      throwsA(isA<TimeoutException>()),
    );
    expect(cancelled, isTrue);
    await controller.close();
  });
}
