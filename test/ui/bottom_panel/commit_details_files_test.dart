import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/commit_details_view.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/file_kind_badge.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import '../../_helpers/diff_view_harness.dart';

final class _FakeReadOps implements GitReadOperations {
  _FakeReadOps(this.commit);
  final CommitInfo commit;

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) =>
      Stream.value(commit);

  @override
  Future<String?> getCommitFullMessage(
    RepoLocation repo,
    CommitSha sha,
  ) async => commit.message;

  final asked = <CommitSha>[];
  final stopped = <CommitSha>[];

  /// What the next read of the files gives.
  Completer<List<FileDiff>> files = Completer();

  @override
  Future<List<FileDiff>> getCommitFiles(
    RepoLocation repo,
    CommitSha sha, {
    Future<void>? cancel,
  }) {
    asked.add(sha);
    unawaited(cancel!.then((_) => stopped.add(sha)));
    return files.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  final a = CommitSha('a' * 40);
  final b = CommitSha('b' * 40);
  final sig = CommitSignature('Test', 'test@example.com', DateTime(2026));
  late _FakeReadOps git;
  late ProviderContainer container;

  Future<void> show(WidgetTester tester, CommitSha? sha) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 600,
              child: sha == null
                  ? null
                  : CommitDetailsView(repo: testRepo(), sha: sha),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// Called by each test, so that its futures run on the clock of the test.
  void start() {
    git = _FakeReadOps(
      CommitInfo(
        sha: a,
        parentShas: const [],
        author: sig,
        committer: sig,
        summary: 'My commit',
        message: 'My commit',
      ),
    );
    container = ProviderContainer(
      overrides: [gitReadOperationsProvider.overrideWithValue(git)],
    );
    addTearDown(container.dispose);
  }

  testWidgets(
    'commit tab lists changed files and clicking one opens Changes',
    (tester) async {
      start();
      await show(tester, a);
      expect(find.byType(AppLoadingState), findsOneWidget);
      git.files.complete([
        fileDiffFixture('lib/a.dart'),
        fileDiffFixture('lib/b.dart'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Files changed (2)'), findsOneWidget);
      expect(find.text('lib/a.dart'), findsOneWidget);
      expect(find.text('lib/b.dart'), findsOneWidget);

      await tester.tap(find.text('lib/b.dart'));
      await tester.pumpAndSettle();

      expect(container.read(bottomPanelTabProvider), 'changes');
      expect(container.read(revealFilePathProvider), 'lib/b.dart');
    },
  );

  testWidgets('going to another commit stops the read of the first', (
    tester,
  ) async {
    start();
    await show(tester, a);
    expect(git.stopped, isEmpty);
    await show(tester, b);
    await tester.pump();
    expect(git.asked, [a, b]);
    expect(git.stopped, [a]);
    await show(tester, null);
    expect(git.stopped, [a, b]);
  });

  testWidgets('a failed list says so and can be read again', (tester) async {
    start();
    await show(tester, a);
    git.files.completeError(StateError('no such object'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('no such object'), findsOneWidget);
    git.files = Completer()..complete(const []);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No files changed'), findsOneWidget);
  });

  testWidgets('a commit of many files builds the rows in view only', (
    tester,
  ) async {
    start();
    git.files.complete([
      for (var i = 0; i < 5000; i++) fileDiffFixture('lib/f$i.dart'),
    ]);
    await show(tester, a);
    await tester.pumpAndSettle();
    expect(find.text('Files changed (5000)'), findsOneWidget);
    expect(find.byType(FileKindBadge).evaluate().length, lessThan(80));
    await tester.scrollUntilVisible(
      find.text('lib/f4999.dart'),
      40000,
      scrollable: find.byType(Scrollable).first,
    );
  });
}
