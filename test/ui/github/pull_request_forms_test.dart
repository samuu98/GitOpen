import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/pull_request_forms.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  testWidgets('PR forms open in AppDialog', (tester) async {
    const pull = (slug: (owner: 'o', repo: 'r'), token: 't', number: 1);
    final app = MaterialApp(
      theme: ThemeData(extensions: [AppPalette.dark()]),
      home: Builder(
        builder: (context) => Scaffold(
          body: Column(
            children: [
              TextButton(
                onPressed: () => showCreatePullRequestDialog(
                  context,
                  send: (_) async => _detail,
                ),
                child: const Text('Create PR'),
              ),
              TextButton(
                onPressed: () => showEditPullRequestDialog(
                  context,
                  _detail,
                  send: (_) async => _detail,
                ),
                child: const Text('Edit PR'),
              ),
              TextButton(
                onPressed: () => showMergePullRequestDialog(
                  context,
                  detail: _detail,
                  pull: pull,
                ),
                child: const Text('Merge PR'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          githubReviewThreadsProvider.overrideWith(
            (_, _) async => const ReviewThreads([]),
          ),
          githubChecksProvider.overrideWith(
            (_, _) async => const CheckSummary(
              total: 0,
              succeeded: 0,
              failed: 0,
              pending: 0,
            ),
          ),
        ],
        child: app,
      ),
    );

    for (final label in ['Create PR', 'Edit PR', 'Merge PR']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsOneWidget);
      Navigator.of(tester.element(find.byType(AppDialog))).pop();
      await tester.pumpAndSettle();
    }
  });
}

final _detail = PullRequestDetail(
  number: 1,
  nodeId: 'node',
  title: 'Title',
  body: 'Body',
  author: 'author',
  state: 'open',
  isDraft: false,
  mergeable: true,
  mergeStateStatus: 'clean',
  baseRef: 'main',
  headRef: 'feature',
  headSha: 'sha',
  htmlUrl: 'https://example.test/pr/1',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);
