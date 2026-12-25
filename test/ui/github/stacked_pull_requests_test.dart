import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/stack_pulls.dart';
import '../../_helpers/stack_repo.dart';

/// The pull requests of stacked branches, over a throwaway repository and an
/// invented GitHub.
void main() {
  late PreviewRepo repo;
  late AppWindow app;
  late StackPulls api;

  setUpAll(loadAppFonts);

  setUp(() {
    api = StackPulls();
    repo = StackRepo.create()
      ..git([
        'config',
        'remote.origin.url',
        'https://github.com/meridian/station',
      ]);
  });
  tearDown(() => repo.delete());

  Future<void> open(WidgetTester tester) async {
    app = await AppWindow.open(
      tester,
      size: const Size(1440, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
      gitHub: api,
      overrides: [
        repoActiveProfileProvider.overrideWith((_, _) async => stackAccount),
      ],
    );
    // Leaving while the history loads would leave its timer.
    await app.waitFor(find.byType(GraphMap));
    app.container.read(mainViewProvider.notifier).state = MainView.github;
    await app.waitFor(find.text(StackPulls.title));
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

  testWidgets('a new one goes into the branch below', (tester) async {
    await open(tester);
    await app.tap(find.text('Create PR'));
    expect(text(tester, 'create-pr-head'), 'feature/alerts');
    expect(text(tester, 'create-pr-base'), PreviewRepo.wind);
    expect(
      find.text(
        'The base is feature/wind-rose, the branch this one stands on.',
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byKey(const Key('create-pr-title')), 'Alerts');
    await app.tap(find.text('Create'));
    await app.waitFor(find.textContaining('#43'));
    expect(api.created.single.base, PreviewRepo.wind);
    await app.close();
  });

  testWidgets('the base follows the head until it is written', (tester) async {
    await open(tester);
    await app.tap(find.text('Create PR'));
    final head = find.byKey(const Key('create-pr-head'));
    final base = find.byKey(const Key('create-pr-base'));
    await tester.enterText(head, 'feature/export');
    expect(text(tester, 'create-pr-base'), 'feature/alerts');
    await tester.enterText(head, 'feature/other');
    await tester.pump();
    expect(text(tester, 'create-pr-base'), 'main');
    expect(find.textContaining('stands on'), findsNothing);
    await tester.enterText(base, 'release');
    await tester.enterText(head, 'feature/export');
    await tester.pump();
    expect(text(tester, 'create-pr-base'), 'release');
    expect(find.textContaining('stands on'), findsNothing);
    await app.close();
  });

  testWidgets('a branch below that is not on the server is no base', (
    tester,
  ) async {
    repo.git([
      'update-ref',
      '-d',
      'refs/remotes/origin/${PreviewRepo.wind}',
    ]);
    await open(tester);
    await app.tap(find.text('Create PR'));
    expect(text(tester, 'create-pr-base'), 'main');
    expect(
      find.text(
        'This branch stands on feature/wind-rose, which is not on the server.',
      ),
      findsOneWidget,
    );
    await app.close();
  });

  testWidgets('the base changes only on a click once the one below is merged', (
    tester,
  ) async {
    api.merged = {PreviewRepo.wind: (number: 41, base: 'main')};
    await open(tester);
    await app.tap(find.text(StackPulls.title));
    await app.waitFor(
      find.text(
        '#41 merged feature/wind-rose into main, and this pull request still '
        'goes into feature/wind-rose.',
      ),
    );
    expect(api.updated, isEmpty);
    await app.tap(find.text('Change base to main'));
    await app.waitFor(find.text('Pull request now goes into main.'));
    expect(api.updated, const [UpdatePullRequestRequest(base: 'main')]);
    expect(find.text('Change base to main'), findsNothing);
    // The branch at the bottom is nobody's child.
    expect(api.asked, isNot(contains('main')));
    await app.close();
  });

  testWidgets('nothing is offered while the one below is open', (tester) async {
    await open(tester);
    await app.tap(find.text(StackPulls.title));
    await app.settle();
    expect(api.asked, contains(PreviewRepo.wind));
    expect(find.textContaining('Change base'), findsNothing);
    await app.close();
  });
}
