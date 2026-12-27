import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/repo_overview_reader.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart'
    show StoppedOperation;
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/fake_repo_overview_reader.dart';

const _repo = RepoLocation(RepoId('repo'), 'D:/work/meridian', 'meridian');
final _sha = CommitSha('9d41e07' * 5);

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  int ahead = 0,
  int behind = 0,
  bool upstream = true,
  bool detached = false,
  bool unborn = false,
  int changed = 0,
  int conflicted = 0,
  InProgressOp operation = InProgressOp.none,
  OperationStep? step,
  StoppedOperation? stopped,
  DateTime? fetchedAt,
}) async {
  final signature = CommitSignature('Ada', 'ada@meridian.dev', DateTime(2026));
  final container = ProviderContainer(
    overrides: [
      repoStatusProvider(_repo).overrideWith(
        (_) async => RepoStatus(
          isDetached: detached,
          isBare: false,
          currentBranch: detached ? null : 'main',
          headSha: _sha,
          ahead: ahead,
          behind: behind,
          entries: [
            for (var i = 0; i < changed; i++)
              WorkingFileEntry(
                path: '$i.txt',
                indexState: WorkingFileState.unmodified,
                workingTreeState: WorkingFileState.modified,
              ),
            for (var i = 0; i < conflicted; i++)
              WorkingFileEntry(
                path: 'c$i.txt',
                indexState: WorkingFileState.unmodified,
                workingTreeState: WorkingFileState.conflicted,
              ),
          ],
        ),
      ),
      branchesProvider(_repo).overrideWith(
        (_) async => [
          if (!detached && !unborn)
            Branch(
              name: 'main',
              fullName: 'refs/heads/main',
              isRemote: false,
              isCurrent: true,
              upstreamFullName: upstream ? 'refs/remotes/origin/main' : null,
              ahead: ahead,
              behind: behind,
            ),
        ],
      ),
      localBranchesProvider(_repo).overrideWith((_) async => []),
      repoStateProvider(_repo).overrideWith((_) async => operation),
      stoppedOperationProvider(_repo).overrideWith((_) async => stopped),
      repoOverviewReaderProvider.overrideWithValue(
        FakeRepoOverviewReader(fetchedAt: fetchedAt, step: step),
      ),
      commitGraphDataProvider(_repo).overrideWith(
        (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return GraphData(
            [
              CommitNode(
                commit: CommitInfo(
                  sha: _sha,
                  parentShas: const [],
                  author: signature,
                  committer: signature,
                  summary: 'Wind',
                  message: 'Wind',
                ),
                lane: 0,
                color: 0,
                topSegments: const [],
                bottomSegments: const [],
              ),
            ],
            {},
            0,
            hasMore: false,
            headSha: _sha,
          );
        },
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: const Scaffold(body: StatusBar(repo: _repo)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('says in words what waits', (tester) async {
    for (final (ahead, behind, words) in [
      (0, 0, 'Nothing to push or pull'),
      (1, 0, '1 commit to push'),
      (3, 0, '3 commits to push'),
      (0, 2, '2 commits to pull'),
      (3, 2, '3 commits to push, 2 to pull'),
    ]) {
      await _pump(tester, ahead: ahead, behind: behind);
      expect(find.text(words), findsOneWidget);
      expect(find.text('main'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('says when there is nothing to compare with', (tester) async {
    await _pump(tester, upstream: false);
    expect(find.text('No upstream'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, unborn: true);
    expect(find.text('No commits yet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, detached: true);
    expect(find.text('Detached at 9d41e07'), findsOneWidget);
    expect(find.text('main'), findsNothing);
  });

  testWidgets('says that the upstream is gone, as git reports it', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'rose.ts': 'one\n'});
    final window = ChangesWindow.open(tester);
    final server = '${repo.path}/.git/server.git';
    await window.git(repo, ['init', '-q', '--bare', server]);
    await window.git(repo, ['remote', 'add', 'origin', server]);
    await window.git(repo, ['switch', '-q', '-c', 'side']);
    await window.git(repo, ['push', '-q', '-u', 'origin', 'side']);
    await window.git(repo, ['push', '-q', 'origin', ':side']);
    await window.git(repo, ['commit', '-q', '--allow-empty', '-m', 'Mine']);
    expect(
      await window.git(repo, [
        'for-each-ref',
        '--format=%(upstream) %(upstream:track)',
        'refs/heads/side',
      ]),
      'refs/remotes/origin/side [gone]\n',
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: window.container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Column(
              children: [
                GitToolbar(repo: repo),
                StatusBar(repo: repo),
              ],
            ),
          ),
        ),
      ),
    );
    await window.untilShown(find.text('side'));
    await window.until(
      () => window.container.read(branchesProvider(repo)).hasValue,
      'the branches',
    );
    expect(find.text('Upstream gone'), findsOneWidget);
    expect(find.text('Nothing to push or pull'), findsNothing);
    expect(find.bySemanticsLabel('Push'), findsOneWidget);
    await window.close();
  });

  testWidgets('an operation in progress takes the left, with its step', (
    tester,
  ) async {
    await _pump(
      tester,
      detached: true,
      operation: InProgressOp.rebase,
      step: (current: 2, total: 5),
    );
    final words = find.text('Rebasing, step 2 of 5');
    expect(
      tester.widget<Text>(words).style!.color,
      AppPalette.dark().accentWarn,
    );
    expect(find.textContaining('Detached'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    // Git counts no steps for these.
    await _pump(tester, ahead: 1, operation: InProgressOp.merge);
    expect(find.text('Merging'), findsOneWidget);
    expect(find.text('main'), findsOneWidget);
  });

  testWidgets('an operation counts the files solved, a merge with its branch', (
    tester,
  ) async {
    for (final (stopped, step, conflicted, words) in [
      (
        const StoppedOperation(
          op: InProgressOp.merge,
          name: 'wind-rose',
          resolved: ['a.txt'],
        ),
        null,
        1,
        'Merging wind-rose, 1 of 2 files solved',
      ),
      (
        const StoppedOperation(
          op: InProgressOp.merge,
          name: 'wind-rose',
          resolved: ['a.txt', 'b.txt'],
        ),
        null,
        0,
        'Merging wind-rose',
      ),
      (
        const StoppedOperation(op: InProgressOp.rebase, name: 'wind-rose'),
        (current: 2, total: 5),
        2,
        'Rebasing, step 2 of 5, 0 of 2 files solved',
      ),
    ]) {
      await _pump(
        tester,
        operation: stopped.op,
        stopped: stopped,
        step: step,
        conflicted: conflicted,
      );
      expect(find.text(words), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }

    // Solved by hand, and not saved yet.
    final container = await _pump(
      tester,
      operation: InProgressOp.merge,
      stopped: const StoppedOperation(
        op: InProgressOp.merge,
        name: 'wind-rose',
      ),
      conflicted: 2,
    );
    final path = (await container.read(repoStatusProvider(_repo).future))
        .entries
        .firstWhere((e) => e.workingTreeState == WorkingFileState.conflicted)
        .path;
    container
        .read(conflictDraftsProvider)
        .choose(_repo, path, (_repo.id, _sha, null), WholeFileChoice.ours);
    await tester.pumpAndSettle();
    expect(
      find.text('Merging wind-rose, 1 of 2 files solved'),
      findsOneWidget,
    );
  });

  testWidgets('the right says what is saved and when git last fetched', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.text('Everything saved'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pump(
      tester,
      changed: 1,
      fetchedAt: DateTime.now().subtract(const Duration(minutes: 2)),
    );
    expect(find.text('1 file changed, last fetch 2 min ago'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, changed: 7);
    expect(find.text('7 files changed'), findsOneWidget);
  });

  testWidgets('never shows the path', (tester) async {
    await _pump(tester);
    expect(find.textContaining('work'), findsNothing);
  });

  testWidgets('a refresh with History off screen ends', (tester) async {
    final container = await _pump(tester);
    var ended = false;
    unawaited(
      container
          .read(actionRunnerProvider)
          .refreshOnly(_repo, const {RefreshScope.graph})
          .then((_) => ended = true),
    );
    await tester.pump(const Duration(seconds: 5));
    expect(ended, isTrue);
  });

  testWidgets('the branch has the colour of its line, once History drew it', (
    tester,
  ) async {
    final container = await _pump(tester);
    final palette = AppPalette.dark();
    Color? color() => tester.widget<Text>(find.text('main')).style!.color;
    expect(color(), palette.accentCurrent);

    container.read(headLineColorProvider(_repo.id).notifier).state = 1;
    await tester.pump();
    expect(color(), palette.lanePalette[1]);
  });
}
