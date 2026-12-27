import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/application/watch/repo_change.dart';
import 'package:gitopen/application/watch/repo_watcher.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/auto_refresh/repo_auto_refresh_scope.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

class _Staging extends Staging {
  _Staging(super.repo);

  void writing({required bool busy}) {
    state = busy
        ? const StagingState(asked: {'a': (whole: true, lines: {})})
        : const StagingState();
  }
}

class _FakeWatcher implements RepoWatcher {
  final controller = StreamController<RepoChange>.broadcast();
  int active = 0;

  @override
  Stream<RepoChange> changes(RepoLocation repo) {
    final single = StreamController<RepoChange>()
      ..onListen = (() => active++)
      ..onCancel = (() async => active--);
    controller.stream.listen(single.add, onDone: single.close);
    return single.stream;
  }
}

/// Counts the actual git work: a status reload is a [getStatus] call; a graph
/// re-log is a [getCommits] call. That is exactly what scoping changes.
class _CountingRead implements GitReadOperations {
  int statusCalls = 0;
  Completer<void>? waiting;
  int commitsCalls = 0;

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) async {
    statusCalls++;
    if (waiting case final gate?) await gate.future;
    return RepoStatus(isDetached: false, isBare: false, entries: [
      WorkingFileEntry(
        path: 'change$statusCalls.txt',
        indexState: WorkingFileState.unmodified,
        workingTreeState: WorkingFileState.modified,
      ),
    ]);
  }

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) {
    commitsCalls++;
    return const Stream<CommitInfo>.empty();
  }

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async => const [];
  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) async => const [];
  @override
  Future<List<Branch>> getBranches(RepoLocation repo) async => const [];
  @override
  Future<List<Tag>> getTags(RepoLocation repo) async => const [];
  @override
  dynamic noSuchMethod(Invocation i) =>
      throw UnimplementedError('${i.memberName} not faked');
}

class _InMemoryStore implements SettingsStore {
  final Map<String, dynamic> values = {};
  @override
  Future<Map<String, dynamic>> readAll() async => values;
  @override
  Future<void> put(String key, dynamic value) async => values[key] = value;
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    _FakeWatcher watcher,
    _CountingRead read,
    RepoLocation repo, {
    bool visible = true,
    _Staging? staging,
  }) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoWatcherProvider.overrideWithValue(watcher),
        if (staging != null) stagingProvider(repo).overrideWith(() => staging),
        gitReadOperationsProvider.overrideWithValue(read),
        appSettingsProvider
            .overrideWith((ref) => AppSettingsNotifier(_InMemoryStore())),
      ],
      child: MaterialApp(
        home: RepoAutoRefreshScope(
          repo: repo,
          visible: visible,
          child: Column(children: [
            Consumer(builder: (context, ref, _) {
              final status = ref.watch(repoStatusProvider(repo)).value;
              return Text('status:${status?.entries.first.path}');
            }),
            Consumer(builder: (context, ref, _) {
              final entries = ref.watch(workingCopyStatusProvider(repo)).value;
              return Text('entries:${entries?.first.path}');
            }),
            Consumer(builder: (context, ref, _) {
              ref.watch(commitGraphDataProvider(repo));
              return const SizedBox();
            }),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('mergeState event reloads status but NOT the graph',
      (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    final statusBase = read.statusCalls;
    final commitsBase = read.commitsCalls;

    watcher.controller.add(RepoChange.mergeState);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(read.statusCalls, greaterThan(statusBase)); // status reloaded
    expect(read.commitsCalls, commitsBase); // graph NOT re-logged
    await watcher.controller.close();
  });

  testWidgets('one status call feeds entries and status on each refresh',
      (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    expect(read.statusCalls, 1);
    expect(find.text('status:change1.txt'), findsOneWidget);
    expect(find.text('entries:change1.txt'), findsOneWidget);

    watcher.controller.add(RepoChange.mergeState);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(read.statusCalls, 2);
    expect(find.text('status:change2.txt'), findsOneWidget);
    expect(find.text('entries:change2.txt'), findsOneWidget);
    await watcher.controller.close();
  });

  testWidgets('head event reloads both status and graph', (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    final statusBase = read.statusCalls;
    final commitsBase = read.commitsCalls;

    watcher.controller.add(RepoChange.head);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(read.statusCalls, greaterThan(statusBase));
    expect(read.commitsCalls, greaterThan(commitsBase));
    await watcher.controller.close();
  });

  testWidgets('watcher events join an action refresh instead of doubling it',
      (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    final statusBase = read.statusCalls;

    // A git action is running: its refresh already covers the worktree.
    final gate = Completer<void>();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RepoAutoRefreshScope)),
    );
    final run = container.read(actionRunnerProvider).runAndRefresh<void>(
      key: 'merge:feature',
      repo: repo,
      scopes: const {RefreshScope.status},
      action: () => gate.future,
    );
    await tester.pump();
    // The write moved .git, so the watcher fires for the same data.
    watcher.controller.add(RepoChange.mergeState);
    watcher.controller.add(RepoChange.workingTree);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(read.statusCalls, statusBase, reason: 'the watcher waits');

    gate.complete();
    await tester.pump();
    await tester.pump();
    await run;
    expect(read.statusCalls, statusBase + 1, reason: 'one refresh, not two');

    // Watching resumes normally afterwards.
    watcher.controller.add(RepoChange.mergeState);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(read.statusCalls, statusBase + 2);
    await watcher.controller.close();
  });

  testWidgets('a change in B while an action refreshes A is not lost', (
    tester,
  ) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repoA = RepoLocation(RepoId.newId(), 'a', 'a');
    final repoB = RepoLocation(RepoId.newId(), 'b', 'b');
    await pump(tester, watcher, read, repoA);
    final gate = Completer<void>();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RepoAutoRefreshScope)),
    );
    final run = container.read(actionRunnerProvider).runAndRefresh<void>(
      key: 'fetch',
      repo: repoA,
      scopes: const {RefreshScope.status},
      action: () => gate.future,
    );
    await tester.pump();
    // Events of A wait for the action, then the user opens B.
    watcher.controller.add(RepoChange.mergeState);
    await tester.pump(const Duration(milliseconds: 500));
    await pump(tester, watcher, read, repoB);
    final statusBase = read.statusCalls;

    watcher.controller.add(RepoChange.mergeState);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(read.statusCalls, statusBase + 1, reason: 'B does not wait for A');

    gate.complete();
    await run;
    await tester.pumpAndSettle();
    await watcher.controller.close();
  });

  testWidgets('only a visible repository is watched and returns fresh', (
    tester,
  ) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    expect(watcher.active, 1);
    await pump(tester, watcher, read, repo, visible: false);
    expect(watcher.active, 0);
    final base = read.statusCalls;
    await pump(tester, watcher, read, repo);
    expect(watcher.active, 1);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(read.statusCalls, base + 1);
    await watcher.controller.close();
  });

  testWidgets('a save during the status read still needs a refresh', (
    tester,
  ) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    final base = read.statusCalls;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RepoAutoRefreshScope)),
    );
    final gate = read.waiting = Completer<void>();
    final run = container.read(actionRunnerProvider).refreshOnly(repo, const {
      RefreshScope.status,
    });
    await tester.pump();
    expect(read.statusCalls, base + 1);
    watcher.controller.add(RepoChange.workingTree);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(read.statusCalls, base + 1);
    gate.complete();
    await run;
    await tester.pumpAndSettle();
    expect(read.statusCalls, base + 2);
    await watcher.controller.close();
  });

  testWidgets('a save waits while lines are being staged', (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    final staging = _Staging(repo);
    await pump(tester, watcher, read, repo, staging: staging);
    final base = read.statusCalls;
    staging.writing(busy: true);
    watcher.controller.add(RepoChange.workingTree);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(read.statusCalls, base);
    staging.writing(busy: false);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(read.statusCalls, base + 1);
    await watcher.controller.close();
  });

  testWidgets('a save waits for both overlapping actions', (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    final base = read.statusCalls;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RepoAutoRefreshScope)),
    );
    Future<void> run(String key, Completer<void> gate) async {
      await container
          .read(actionRunnerProvider)
          .runAndRefresh<void>(
            key: key,
            repo: repo,
            scopes: const {},
            action: () => gate.future,
          );
    }

    final first = Completer<void>();
    final second = Completer<void>();
    final a = run('fetch', first);
    await tester.pump();
    watcher.controller.add(RepoChange.workingTree);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final b = run('edit', second);
    await tester.pump();
    first.complete();
    await a;
    await tester.pumpAndSettle();
    expect(read.statusCalls, base);
    second.complete();
    await b;
    await tester.pumpAndSettle();
    expect(read.statusCalls, base + 1);
    await watcher.controller.close();
  });

  testWidgets('two bursts within a second wait for a trailing read', (
    tester,
  ) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    for (var i = 0; i < 2; i++) {
      watcher.controller.add(RepoChange.workingTree);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(read.statusCalls, 2);
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(read.statusCalls, 3);
    await watcher.controller.close();
  });

  testWidgets('a steady stream of events still refreshes', (tester) async {
    final watcher = _FakeWatcher();
    final read = _CountingRead();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await pump(tester, watcher, read, repo);
    final statusBase = read.statusCalls;
    for (var i = 0; i < 25; i++) {
      watcher.controller.add(RepoChange.staged);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(read.statusCalls, statusBase + 1);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    await watcher.controller.close();
  });

  testWidgets('autoRefresh off → subscription settles to none', (tester) async {
    final watcher = _FakeWatcher();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    final store = _InMemoryStore()..values['auto_refresh'] = false;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoWatcherProvider.overrideWithValue(watcher),
        gitReadOperationsProvider.overrideWithValue(_CountingRead()),
        appSettingsProvider.overrideWith((ref) => AppSettingsNotifier(store)),
      ],
      child: MaterialApp(
        home: RepoAutoRefreshScope(repo: repo, child: const SizedBox()),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(watcher.active, 0);
    await watcher.controller.close();
  });
}
