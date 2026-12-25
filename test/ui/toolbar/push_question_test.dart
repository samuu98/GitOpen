import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/stack_repo.dart';

void main() {
  setUpAll(loadWindowFonts);

  Future<AppWindow> ask(WidgetTester tester, PreviewRepo repo) async {
    addTearDown(repo.delete);
    // Where a push goes is not always where the branches come from.
    repo.git([
      'config',
      'remote.origin.pushurl',
      'https://ada:hunter2@example.test/almanac.git',
    ]);
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    final push = find.descendant(
      of: find.byType(GitToolbar),
      matching: find.textContaining('Push'),
    );
    // Twice, before git says where it goes: it is asked once.
    await tester.tap(push);
    await tester.tap(push);
    await app.waitFor(find.byType(ConfirmDialog));
    await app.settle();
    expect(find.text('Push to origin?'), findsOneWidget);
    expect(find.textContaining('example.test/almanac.git'), findsOneWidget);
    expect(find.textContaining('hunter2'), findsNothing);
    return app;
  }

  testWidgets('says how many commits of which branch go, and where', (
    tester,
  ) async {
    final repo = StackRepo.create()
      ..commit('Ada Lind', 'Warn twice', {'src/twice.ts': 'export {};\n'});
    final app = await ask(tester, repo);
    expect(
      find.textContaining('This sends 1 commit of "feature/alerts" to origin:'),
      findsOneWidget,
    );
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  testWidgets('says that the server gets a new branch', (tester) async {
    final repo = StackRepo.create()
      ..git(['switch', '-q', '-c', 'feature/tides'])
      ..commit('Ada Lind', 'Draw the tides', {'src/tides.ts': 'export {};\n'})
      ..commit('Ada Lind', 'Name the tides', {'src/names.ts': 'export {};\n'});
    final app = await ask(tester, repo);
    expect(
      find.textContaining(
        'origin does not have "feature/tides" yet. This sends '
        '"feature/tides" with 2 commits that are not there:',
      ),
      findsOneWidget,
    );
    await app.tap(find.text('Cancel'));
    await app.close();
  });
}
