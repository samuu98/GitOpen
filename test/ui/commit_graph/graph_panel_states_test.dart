import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  testWidgets(
    'graph loading, error retry, and empty repository use panel states',
    (tester) async {
      final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
      var calls = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            commitGraphDataProvider(repo).overrideWith((ref) async {
              calls++;
              if (calls == 1) throw StateError('graph unavailable');
              return GraphData([], {}, 0, hasMore: false);
            }),
            repoStatusProvider(repo).overrideWith(
              (ref) async => const RepoStatus(
                isDetached: false,
                isBare: false,
                entries: [],
              ),
            ),
            bisectStateProvider(repo).overrideWith((ref) async => null),
            branchParentsProvider(repo).overrideWith(
              (ref) async => const BranchParents.none(),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 500,
                child: CommitGraphPanel(repo: repo),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(SkeletonHandoff), findsOneWidget);
      await tester.pump();
      await tester.pump();
      expect(find.byType(AppErrorState), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(calls, 2);
      expect(find.byType(AppEmptyState), findsOneWidget);
      expect(find.text('No commits in this repository'), findsOneWidget);
    },
  );

  testWidgets('a detached head is marked once the status is known', (
    tester,
  ) async {
    const repo = RepoLocation(RepoId('r'), '/r', 'r');
    final sha = CommitSha('a' * 40);
    final author = CommitSignature('Ada', 'ada@x.io', DateTime(2026));
    final node = CommitNode(
      commit: CommitInfo(
        sha: sha,
        parentShas: const [],
        author: author,
        committer: author,
        summary: 'Commit',
        message: 'Commit',
      ),
      lane: 0,
      color: 0,
      topSegments: const [],
      bottomSegments: const [],
    );
    final status = Completer<RepoStatus>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          commitGraphDataProvider(repo).overrideWith(
            (ref) async =>
                GraphData([node], {}, 0, hasMore: false, isDetached: true),
          ),
          bisectStateProvider(repo).overrideWith((ref) async => null),
          branchParentsProvider(repo).overrideWith(
            (ref) async => const BranchParents.none(),
          ),
          repoStatusProvider(repo).overrideWith((ref) => status.future),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: CommitGraphPanel(repo: repo)),
        ),
      ),
    );
    await tester.pump();
    CommitSha? marked() =>
        tester.widget<GraphMap>(find.byType(GraphMap)).headSha;
    expect(marked(), isNull);
    status.complete(
      RepoStatus(
        isDetached: true,
        isBare: false,
        headSha: sha,
        entries: const [],
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(marked(), sha);
  });

  testWidgets('the colour of the line HEAD is on goes to who asks', (
    tester,
  ) async {
    const repo = RepoLocation(RepoId('r'), '/r', 'r');
    final sha = CommitSha('a' * 40);
    final author = CommitSignature('Ada', 'ada@x.io', DateTime(2026));
    final node = CommitNode(
      commit: CommitInfo(
        sha: sha,
        parentShas: const [],
        author: author,
        committer: author,
        summary: 'Commit',
        message: 'Commit',
      ),
      lane: 0,
      color: 3,
      topSegments: const [],
      bottomSegments: const [],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          commitGraphDataProvider(repo).overrideWith(
            (ref) async =>
                GraphData([node], {}, 0, hasMore: false, headSha: sha),
          ),
          bisectStateProvider(repo).overrideWith((ref) async => null),
          branchParentsProvider(repo).overrideWith(
            (ref) async => const BranchParents.none(),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: CommitGraphPanel(repo: repo)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CommitGraphPanel)),
    );
    expect(container.read(headLineColorProvider(repo.id)), 3);
  });
}
