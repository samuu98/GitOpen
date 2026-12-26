import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/stash_safety_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/operations/toast_overlay.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

class _StashSafetyFake implements StashSafetyOperations {
  int preserveCalls = 0;
  bool? pop;

  @override
  Future<GitResult<List<String>>> overlap(
    RepoLocation repo,
    Stash stash,
  ) async => const GitSuccess(['same file.txt', 'other.txt']);

  @override
  Future<GitResult<StashRestoreResult>> applyPreservingLocal(
    RepoLocation repo,
    Stash stash, {
    required bool pop,
  }) async {
    preserveCalls++;
    this.pop = pop;
    return const GitSuccess(StashRestoreResult());
  }
}

/// Fake write whose `merge` returns a canned result, so the controller's
/// snackbar/feedback behaviour can be driven without git.
class _FakeWrite implements GitWriteOperations {
  GitResult<MergeOutcome> mergeResult = const GitSuccess<MergeOutcome>(
    MergeUpToDate(),
  );
  final checkoutCompleter = Completer<GitResult<void>>();
  String? checkoutRef;
  UnknownCommits? unknown;
  final forced = <ForcePushTarget>[];

  @override
  Future<GitResult<UnknownCommits?>> checkForcePush(
    RepoLocation r,
    ForcePushTarget target,
  ) async => GitSuccess(unknown);

  @override
  Stream<GitProgress> forcePush(
    RepoLocation r,
    ForcePushTarget target, {
    AuthSpec? auth,
  }) {
    forced.add(target);
    return const Stream.empty();
  }

  @override
  Future<GitResult<void>> checkout(
    RepoLocation r,
    String ref, {
    bool force = false,
    bool detach = false,
  }) {
    checkoutRef = ref;
    return checkoutCompleter.future;
  }

  @override
  Future<GitResult<MergeOutcome>> merge(
    RepoLocation r,
    String ref, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
  }) async => mergeResult;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _StatusFake implements GitReadOperations {
  final statusCompleter = Completer<RepoStatus>();
  final _reloaded = Completer<RepoStatus>();
  int statusCalls = 0;

  /// Lets the reload that follows the checkout resolve.
  void releaseSecondStatus(RepoStatus status) => _reloaded.complete(status);

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) {
    statusCalls++;
    return statusCalls == 1 ? statusCompleter.future : _reloaded.future;
  }

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async {
    return const [
      Branch(
        name: 'feature',
        fullName: 'refs/heads/feature',
        isRemote: false,
        isCurrent: true,
        ahead: 0,
        behind: 0,
      ),
    ];
  }

  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) async {
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

RepoStatus _statusOn(String branch) => RepoStatus(
  currentBranch: branch,
  isDetached: false,
  isBare: false,
  entries: const [],
);

void main() {
  final repo = RepoLocation(RepoId.newId(), 'unused', 'test');

  GitActionsService service(_FakeWrite write) => GitActionsService(
    write: write,
    restorePoints: FakeRestorePoints(),
    resolveProfile: (_) async => null,
    errorText: (e) => e.toString(),
  );

  ProviderContainer containerWith(List<Override> overrides) {
    final container = ProviderContainer(
      overrides: [
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Widget host(ProviderContainer container, Widget body) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(
          body: Stack(children: [body, const ToastOverlay()]),
        ),
      ),
    );
  }

  Widget mergeButton() => Consumer(
    builder: (context, ref, _) => Center(
      child: ElevatedButton(
        onPressed: () => ref
            .read(gitActionsControllerProvider)
            .merge(repo, 'feature', MergeStrategy.defaultStrategy),
        child: const Text('merge'),
      ),
    ),
  );

  testWidgets('merge conflict surfaces a conflict failure toast', (
    tester,
  ) async {
    final write = _FakeWrite()
      ..mergeResult = const GitSuccess<MergeOutcome>(
        MergeConflict(['a.txt', 'b.txt']),
      );
    final container = containerWith([
      gitActionsServiceProvider.overrideWithValue(service(write)),
    ]);
    await tester.pumpWidget(host(container, mergeButton()));
    await tester.tap(find.text('merge'));
    await tester.pump(); // run the tap handler / start the future
    await tester.pump(const Duration(milliseconds: 50)); // complete + toast

    // The graph shows the conflict by itself.
    expect(
      find.text('Merge conflict in 2 files. Solve them to go on.'),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a conflict says where it is to a person who is elsewhere', (
    tester,
  ) async {
    final write = _FakeWrite()
      ..mergeResult = const GitSuccess<MergeOutcome>(MergeConflict(['a.txt']));
    final container = containerWith([
      gitActionsServiceProvider.overrideWithValue(service(write)),
    ]);
    container.read(mainViewProvider.notifier).state = MainView.activity;
    await tester.pumpWidget(host(container, mergeButton()));
    await tester.tap(find.text('merge'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.text(
        'Merge conflict in 1 file. Solve it to go on. Changes shows the '
        'conflict.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('merge success shows no message at all', (tester) async {
    final write = _FakeWrite()
      ..mergeResult = const GitSuccess<MergeOutcome>(MergeUpToDate());
    final container = containerWith([
      gitActionsServiceProvider.overrideWithValue(service(write)),
    ]);
    await tester.pumpWidget(host(container, mergeButton()));
    await tester.tap(find.text('merge'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(SnackBar), findsNothing);
    expect(container.read(operationsProvider), isEmpty);
  });

  testWidgets('a force push over unknown commits asks a second time', (
    tester,
  ) async {
    const target = ForcePushTarget(
      branch: 'topic',
      sha: '1234567890',
      remote: 'origin',
      urls: ['https://example.com/r.git'],
      ref: 'refs/heads/topic',
      hasUpstream: true,
    );
    final subject = 'a long subject ' * 12;
    final write = _FakeWrite()
      ..unknown = UnknownCommits(7, ['abc1234 $subject', 'def5678 second']);
    final container = containerWith([
      gitActionsServiceProvider.overrideWithValue(service(write)),
    ]);
    // The narrowest window, with text at 130%.
    tester.view
      ..physicalSize = const Size(800, 500)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      host(
        container,
        Consumer(
          builder: (context, ref, _) => ElevatedButton(
            onPressed: () => ref
                .read(gitActionsControllerProvider)
                .forcePush(context, repo, target),
            child: const Text('push'),
          ),
        ),
      ),
    );

    Future<void> answer(Future<void> Function() press) async {
      await tester.tap(find.text('push'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      for (final part in ['7 commits', 'abc1234', 'def5678', 'and 5 more']) {
        expect(find.textContaining(part), findsOneWidget);
      }
      expect(find.textContaining('never'), findsNothing);
      expect(find.textContaining('merge'), findsNothing);
      await press();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await answer(() => tester.tap(find.text('Cancel')));
    expect(write.forced, isEmpty);
    await answer(() => holdToConfirm(tester, 'Remove them'));
    expect(write.forced, [target]);
    // Lets the timers of the toast end.
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('checkout stays busy until the watched status refreshes', (
    tester,
  ) async {
    final write = _FakeWrite();
    final read = _StatusFake();
    final container = containerWith([
      gitActionsServiceProvider.overrideWithValue(service(write)),
      gitReadOperationsProvider.overrideWithValue(read),
    ]);

    await tester.pumpWidget(
      host(
        container,
        Consumer(
          builder: (context, ref, _) {
            // The status panel is on screen, so the action must wait for it.
            ref.watch(repoStatusProvider(repo));
            return ElevatedButton(
              onPressed: () => ref
                  .read(gitActionsControllerProvider)
                  .checkout(repo, 'feature'),
              child: const Text('checkout'),
            );
          },
        ),
      ),
    );
    read.statusCompleter.complete(_statusOn('main'));
    await tester.pump();
    expect(read.statusCalls, 1);

    await tester.tap(find.text('checkout'));
    await tester.pump();
    expect(write.checkoutRef, 'feature');
    expect(container.read(busyProvider).isBusy, isTrue);
    expect(container.read(busyProvider).label, 'Checking out feature…');

    write.checkoutCompleter.complete(const GitSuccess<void>(null));
    await tester.pump();

    expect(read.statusCalls, 2, reason: 'the status reload started');
    expect(container.read(busyProvider).isBusy, isTrue);

    read.releaseSecondStatus(_statusOn('feature'));
    await tester.pump();
    await tester.pump();

    expect(container.read(busyProvider).isBusy, isFalse);
  });

  testWidgets('stash overlap dialog lists files and wires cancel and apply', (
    tester,
  ) async {
    final safety = _StashSafetyFake();
    final points = FakeRestorePoints()..uncovered = const ['huge.bin'];
    final stash = Stash(
      index: 0,
      sha: CommitSha('abcd1234'),
      message: 'wip',
      createdAt: DateTime(2026),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          stashSafetyOperationsProvider.overrideWithValue(safety),
          restorePointsProvider.overrideWithValue(points),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () => ref
                    .read(gitActionsControllerProvider)
                    .stashPop(context, repo, stash),
                child: const Text('Pop stash'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Pop stash'));
    await tester.pumpAndSettle();
    expect(find.text('same file.txt'), findsOneWidget);
    expect(find.text('other.txt'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(safety.preserveCalls, 0);

    await tester.tap(find.text('Pop stash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stash my changes and pop'));
    await tester.pumpAndSettle();
    expect(find.textContaining('huge.bin'), findsOneWidget);
    expect(safety.preserveCalls, 0, reason: 'waits for the uncovered file');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(points.actions, ['Pop stash "wip"']);
    expect(points.completed, 1);
    expect(safety.preserveCalls, 1);
    expect(safety.pop, isTrue);
  });
}
