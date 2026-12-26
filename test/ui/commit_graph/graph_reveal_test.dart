import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/graph_repo.dart';
import '../../_helpers/in_memory_db.dart';
import '../../_helpers/operations.dart';

/// The History panel over one real repository.
class _Panel {
  _Panel(this.tester, this.repo) {
    container = ProviderContainer(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(GitCliReadOperations()),
        bisectStateProvider(repo.location).overrideWith((ref) async => null),
        appDatabaseProvider.overrideWithValue(newInMemoryDb()),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
      ],
    );
    addTearDown(container.dispose);
  }

  final WidgetTester tester;
  final GraphRepo repo;
  late final ProviderContainer container;

  Future<void> show() async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(body: CommitGraphPanel(repo: repo.location)),
        ),
      ),
    );
    await waitFor(() => find.byType(CommitRow).evaluate().isNotEmpty);
  }

  /// Lets git answer until [done].
  Future<void> waitFor(bool Function() done) async {
    final watch = Stopwatch()..start();
    while (!done() && watch.elapsed < const Duration(seconds: 90)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue, reason: 'still waiting');
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void ask(String sha) => container
      .read(scrollRequestProvider.notifier)
      .show(repo.location.id, CommitSha(sha));

  Future<void> answered() =>
      waitFor(() => container.read(scrollRequestProvider) == null);

  ScrollPosition get position => tester
      .stateList<ScrollableState>(find.byType(Scrollable))
      .firstWhere((s) => s.position.axis == Axis.vertical)
      .position;

  List<RunningOperation> get told => container.read(operationsProvider);
}

/// The row of a commit, only when it is really in view.
Finder _row(String summary) => find
    .descendant(of: find.byType(CommitRow), matching: find.text(summary))
    .hitTestable();

void main() {
  test('a reveal is forgotten across a round trip to another repository', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final active = container.read(activeWorkspaceIdProvider.notifier);
    final repo = RepoId.newId();
    active.state = repo;
    final sha = CommitSha('a' * 40);
    void ask() =>
        container.read(scrollRequestProvider.notifier).show(repo, sha);
    ask();
    final first = container.read(scrollRequestProvider);
    active.state = RepoId.newId();
    ask();
    expect(container.read(scrollRequestProvider), isNull);
    active.state = repo;
    expect(container.read(scrollRequestProvider), isNull);
    ask();
    expect(container.read(scrollRequestProvider), isNot(same(first)));
  });

  Future<(_Panel, String)> open(WidgetTester tester, {String? old}) async {
    final repo = (await tester.runAsync(() => GraphRepo.create(1500)))!;
    addTearDown(() => tester.runAsync(repo.dispose));
    final sha = await tester.runAsync(
      () => repo.git(['log', '--format=%H', '--grep=^${old ?? 'c100'}\$']),
    );
    return (_Panel(tester, repo), sha!);
  }

  testWidgets('a commit older than the pages read so far', (tester) async {
    final (panel, sha) = await open(tester);
    await panel.show();
    expect(_row('c100'), findsNothing);

    panel.ask(sha);
    await panel.answered();
    expect(_row('c100'), findsOneWidget);

    // Asked again after the user has scrolled away.
    panel.position.jumpTo(0);
    await tester.pump();
    expect(_row('c100'), findsNothing);
    panel.ask(sha);
    await panel.answered();
    expect(_row('c100'), findsOneWidget);
    expect(panel.told, isEmpty);
  });

  testWidgets('a commit asked for from another view', (tester) async {
    final (panel, sha) = await open(tester);
    panel.ask(sha);
    await panel.show();
    await panel.answered();
    expect(_row('c100'), findsOneWidget);
  });

  testWidgets('a commit the search leaves out', (tester) async {
    final (panel, sha) = await open(tester);
    await panel.show();
    final text = commitSearchTextProvider(panel.repo.location.id);
    panel.container.read(text.notifier).state = 'c1499';
    await panel.waitFor(
      () => find.byType(CommitRow).evaluate().length == 1,
    );

    panel.ask(sha);
    await panel.answered();
    expect(_row('c100'), findsOneWidget);
    expect(panel.container.read(text), isEmpty);
    expect(panel.told.single.label, contains('Search cleared'));
  });

  testWidgets('a commit no branch or tag reaches', (tester) async {
    final (panel, _) = await open(tester);
    final lost = (await tester.runAsync(() async {
      final tree = await panel.repo.git(['rev-parse', 'HEAD^{tree}']);
      return panel.repo.git(['commit-tree', tree, '-m', 'lost']);
    }))!;
    await panel.show();

    panel.ask(lost);
    await panel.answered();
    expect(panel.told.single.status, OperationStatus.failed);
    expect(
      panel.told.single.errorMessage,
      'No visible branch or tag contains commit ${CommitSha(lost).short()}.',
    );
  });

  testWidgets('an opened commit stays open under newer ones', (tester) async {
    final (panel, _) = await open(tester);
    final location = panel.repo.location;
    final graph = commitGraphDataProvider(location);
    final opened = openedCommitProvider(location.id);
    await panel.show();
    final sha = panel.container.read(graph).value!.nodes[290].commit.sha;
    panel.container.read(opened.notifier).state = sha;
    await panel.waitFor(() => !panel.container.read(graph).isLoading);
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await panel.repo.commit('on top');
      }
    });
    panel.container
      ..invalidate(localBranchesProvider(location))
      ..invalidate(graph);
    await panel.waitFor(() {
      final now = panel.container.read(graph);
      return !now.isLoading &&
          now.value!.nodes.first.commit.summary == 'on top';
    });
    expect(panel.container.read(opened), sha);
    expect(
      tester.widget<GraphMap>(find.byType(GraphMap)).openIndex,
      310,
    );
  });

  testWidgets('a refresh keeps the place in the list', (tester) async {
    final (panel, sha) = await open(tester);
    await panel.show();
    panel.ask(sha);
    await panel.answered();
    final place = panel.position.pixels;

    await tester.runAsync(() => panel.repo.commit('on top'));
    panel.container
      ..invalidate(localBranchesProvider(panel.repo.location))
      ..invalidate(commitGraphDataProvider(panel.repo.location));
    var blank = false;
    await panel.waitFor(() {
      blank |= find.byType(GraphMap).evaluate().isEmpty;
      final graph = panel.container.read(
        commitGraphDataProvider(panel.repo.location),
      );
      return !graph.isLoading &&
          graph.value!.nodes.first.commit.summary == 'on top';
    });
    expect(blank, isFalse);
    expect(panel.position.pixels, place);
    expect(
      panel.container
          .read(commitGraphDataProvider(panel.repo.location))
          .value!
          .nodes
          .length,
      greaterThan(1200),
    );
  });
}
