import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/branch_visibility_provider.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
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

  CommitSha? get opened =>
      container.read(openedCommitProvider(repo.location.id));
  set opened(CommitSha? sha) =>
      container.read(openedCommitProvider(repo.location.id).notifier).state =
          sha;
  StateController<String> get search =>
      container.read(commitSearchTextProvider(repo.location.id).notifier);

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
          .read(hiddenRefsProvider(repo.location.id).notifier)
          .toggle('refs/heads/side');
      expect(_shas(await history.read()), isNot(contains(sha)));
      expect(_shas(await history.read()), hasLength(5));
    });

    test('hiding the last pair also hides the remote HEAD alias', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['update-ref', 'refs/remotes/origin/main', 'main']);
      await repo.git([
        'symbolic-ref',
        'refs/remotes/origin/HEAD',
        'refs/remotes/origin/main',
      ]);
      final history = _History(repo);
      expect(_shas(await history.read()), hasLength(5));
      final visibility =
          history.container.read(hiddenRefsProvider(repo.location.id).notifier)
            ..toggle('refs/heads/main')
            ..toggle('refs/remotes/origin/main');
      expect(_shas(await history.read()), isEmpty);
      expect(
        await history.container.read(commitCountProvider(repo.location).future),
        0,
      );
      visibility.toggle('refs/heads/main');
      final restored = await history.read();
      expect(_shas(restored), hasLength(5));
      expect(restored.refsBySha.values.single.single.syncedRemotes, isEmpty);
    });

    test('hiding the last branch does not fall back to all refs', () async {
      final repo = await _repo(5, sides: 0);
      final history = _History(repo);
      await history.read();
      history.container
          .read(hiddenRefsProvider(repo.location.id).notifier)
          .toggle('refs/heads/main');
      expect(_shas(await history.read()), isEmpty);
      expect(
        await history.container.read(commitCountProvider(repo.location).future),
        0,
      );
    });

    test('a branch hidden in one repository shows in another', () async {
      final repo = await _repo(5, sides: 0);
      await repo.git(['checkout', '-q', '-b', 'side']);
      final sha = await repo.commit('on side');
      final history = _History(repo);
      final other = RepoLocation(RepoId.newId(), repo.location.path, 'other');
      history.container
        ..listen(commitCountProvider(repo.location), (_, _) {})
        ..listen(commitCountProvider(other), (_, _) {})
        ..read(
          hiddenRefsProvider(other.id).notifier,
        ).toggle('refs/heads/side');
      Future<int> count(RepoLocation repo) =>
          history.container.read(commitCountProvider(repo).future);
      expect(_shas(await history.read()), contains(sha));
      expect(await count(repo.location), 6);
      expect(await count(other), 5);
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

    test('go down to the opened commit when others come on top', () async {
      final repo = await _repo(1000);
      final history = _History(repo)
        ..opened = CommitSha(_shas(await _History(repo).read())[280]);
      await history.read();
      final opened = history.opened!.value;
      for (var i = 0; i < 25; i++) {
        await repo.commit('on top $i');
      }
      final data = await history.refresh();
      expect(_shas(data).indexOf(opened), 305);
      expect(data.nodes, hasLength(600));
      expect(data.hasMore, isTrue);
      final whole = await _History(repo).readTo(600);
      expect(data.nodes, whole.nodes);

      // Also with the list scrolled back to its first page.
      history.container.read(graphPagesProvider(repo.location)).rowsInUse = 300;
      await repo.commit('one more');
      expect(_shas(await history.refresh()).indexOf(opened), 306);
    });

    test('of a search go down to the opened hit', () async {
      final repo = await _repo(1000, sides: 0);
      final history = _History(repo)..search.state = 'c';
      final last = _shas(await history.read())[299];
      history.opened = CommitSha(last);
      await repo.commit('c on top');
      expect(_shas(await history.refresh()).indexOf(last), 300);
    });

    test('are not read for an opened commit that is not there', () async {
      final repo = await _repo(1000, sides: 0);
      final history = _History(repo);
      final tip = _shas(await history.read()).first;
      history.opened = CommitSha(tip);
      await repo.git(['reset', '-q', '--soft', 'HEAD~1']);
      await repo.commit('instead');
      final data = await history.refresh();
      expect(_shas(data), isNot(contains(tip)));
      expect(data.nodes, hasLength(300));

      // Nor for one that a new search leaves out.
      history
        ..opened = CommitSha(_shas(data).first)
        ..search.state = 'c';
      final hits = await history.read();
      expect(hits.nodes, hasLength(300));
      expect(hits.hasMore, isTrue);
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
