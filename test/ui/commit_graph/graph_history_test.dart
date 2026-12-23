import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/branch_visibility_provider.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';

import '../../_helpers/graph_repo.dart';

/// History over one real repository.
class _History {
  _History(this.repo) {
    container = ProviderContainer(
      overrides: [gitReadOperationsProvider.overrideWithValue(git)],
    );
    addTearDown(container.dispose);
    container.listen(commitGraphDataProvider(repo.location), (_, _) {});
  }

  final GraphRepo repo;
  final SpyRead git = SpyRead();
  late final ProviderContainer container;

  Future<GraphData> read() =>
      container.read(commitGraphDataProvider(repo.location).future);

  Future<GraphData> readTo(int count) {
    container.read(graphLimitProvider(repo.location).notifier).state = count;
    return read();
  }

  /// What a commit or a fetch does.
  Future<GraphData> refresh() {
    container
      ..invalidate(localBranchesProvider(repo.location))
      ..invalidate(remoteBranchesProvider(repo.location))
      ..invalidate(commitGraphDataProvider(repo.location));
    return read();
  }
}

Future<GraphRepo> _repo(int commits, {int sides = 4}) async {
  final repo = await GraphRepo.create(commits, sides: sides);
  addTearDown(repo.dispose);
  return repo;
}

List<String> _shas(GraphData data) => [
  for (final node in data.nodes) node.commit.sha.value,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('what is shown', () {
    test('a commit on a detached head', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['checkout', '-q', '--detach']);
      final sha = await repo.commit('on no branch');
      final history = _History(repo);
      final data = await history.read();
      expect(_shas(data).first, sha);
      expect(data.isDetached, isTrue);

      final next = await repo.commit('another');
      expect(_shas(await history.refresh()).take(2), [next, sha]);
    });

    test('the commits a stopped rebase has made', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['branch', 'base', 'HEAD~3']);
      await repo.git(['checkout', '-q', 'base']);
      final onto = await repo.commit('new base');
      await repo.git(['checkout', '-q', 'main']);
      await repo
          .git(['rebase', '-q', '--exec', 'false', 'base'])
          .then<void>(
            (_) => fail('the rebase should have stopped'),
            onError: (Object _) {},
          );
      final head = await repo.git(['rev-parse', 'HEAD']);
      expect(head, isNot(onto));
      expect(_shas(await _History(repo).read()), contains(head));
    });

    test('commits that only a tag reaches', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['checkout', '-q', '--detach']);
      final sha = await repo.commit('released');
      await repo.git(['tag', '-a', '-m', 'v1', 'v1']);
      await repo.git(['tag', 'file', 'HEAD:f1.txt']);
      await repo.git(['checkout', '-q', 'main']);
      final data = await _History(repo).read();
      expect(_shas(data), contains(sha));
      expect(data.refsBySha[sha]!.single.name, 'v1');
    });

    test('a hidden branch stays hidden, checked out or not', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['checkout', '-q', '-b', 'side']);
      final sha = await repo.commit('on side');
      final history = _History(repo);
      expect(_shas(await history.read()), contains(sha));
      history.container
          .read(hiddenRefsProvider.notifier)
          .toggle('refs/heads/side');
      expect(_shas(await history.read()), isNot(contains(sha)));
      expect(_shas(await history.read()), hasLength(5));
    });

    test('a branch without commits yet leaves the others', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['checkout', '-q', '--orphan', 'fresh']);
      expect((await _History(repo).read()).nodes, hasLength(5));
    });
  });

  group('pages', () {
    test('give the same rows and lines as one single load', () async {
      final repo = await _repo(1000);
      final paged = _History(repo);
      var data = await paged.read();
      expect(data.nodes, hasLength(300));
      expect(data.hasMore, isTrue);
      for (final count in [600, 900, 1200]) {
        final before = data.nodes;
        data = await paged.readTo(count);
        expect(data.nodes.take(before.length), before);
      }
      expect(
        [for (final log in paged.git.logs) log.skip],
        [null, 300, 600, 900],
      );
      expect(paged.git.handed, [300, 300, 300, 100]);
      expect(data.hasMore, isFalse);

      final whole = await _History(repo).readTo(1200);
      expect(whole.nodes, hasLength(1000));
      expect(data.nodes, whole.nodes);
      expect(data.maxLane, whole.maxLane);
      expect(data.maxLane, greaterThan(1));
    });

    test('of a search go on after its last hit', () async {
      final repo = await _repo(1000, sides: 0);
      final history = _History(repo);
      history.container
              .read(commitSearchTextProvider(repo.location.id).notifier)
              .state =
          'c';
      await history.read();
      final data = await history.readTo(600);
      expect(history.git.logs.last.skip, 300);
      expect(_shas(data).toSet(), hasLength(600));
    });

    test('stay when a ref moves over commits already shown', () async {
      final repo = await _repo(700);
      final history = _History(repo);
      final before = await history.readTo(600);
      final reads = history.git.logs.length;

      final again = await history.refresh();
      expect(again.nodes, same(before.nodes));

      await repo.git(['branch', 'here', 'main~3']);
      final added = await history.refresh();
      final at = await repo.git(['rev-parse', 'here']);
      expect(added.refsBySha[at]!.single.name, 'here');
      expect(added.nodes, same(before.nodes));

      await repo.git(['branch', '-q', '-D', 'here']);
      expect((await history.refresh()).nodes, same(before.nodes));
      expect(history.git.logs, hasLength(reads));
    });

    test('start again when a commit comes on top', () async {
      final repo = await _repo(700);
      final history = _History(repo);
      await history.readTo(600);
      final reads = history.git.logs.length;
      final sha = await repo.commit('on top');
      final data = await history.refresh();
      expect(_shas(data).first, sha);
      expect(data.nodes, hasLength(600));
      expect(history.git.logs, hasLength(reads + 1));

      final next = await history.readTo(900);
      expect(history.git.logs.last.skip, 600);
      final whole = await _History(repo).readTo(900);
      expect(next.nodes, whole.nodes);
    });

    test('start again when a branch above the others goes', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['checkout', '-q', '-b', 'side']);
      final sha = await repo.commit('on side');
      await repo.git(['checkout', '-q', 'main']);
      final history = _History(repo);
      expect(_shas(await history.read()), contains(sha));
      await repo.git(['branch', '-q', '-D', 'side']);
      expect(_shas(await history.refresh()), isNot(contains(sha)));
    });

    test('read twice at once are read one after the other', () async {
      final repo = await _repo(1000);
      final history = _History(repo);
      await history.read();
      final second = history.readTo(600);
      final third = history.readTo(900);
      await second;
      final data = await third;
      expect(_shas(data).toSet(), hasLength(900));
      expect(data.nodes, (await _History(repo).readTo(900)).nodes);
    });
  });
}
