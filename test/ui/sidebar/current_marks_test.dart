import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadWindowFonts);
  for (final theme in AppTheme.values) {
    testWidgets('current branch and worktree fit at 130% in ${theme.name}', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final previous = goldenFileComparator;
      goldenFileComparator = PipelineScreenshotComparator('linea-fix-x');
      final repos = await TwoRepos.open(
        tester,
        commits: 3,
        size: const Size(1024, 700),
        theme: theme,
      );
      final app = repos.app;
      try {
        await app.press(LogicalKeyboardKey.keyB, control: true);
        await app.waitFor(find.textContaining('Local branches'));
        await app.tap(find.textContaining('Worktrees'));
        final ticks = find.descendant(
          of: find.byType(Sidebar),
          matching: find.byIcon(Icons.check),
        );
        expect(ticks.hitTestable(), findsNWidgets(2));
        await expectLater(
          find.byType(GitOpenApp),
          matchesGoldenFile('marks-${theme.name}.png'),
        );
      } finally {
        goldenFileComparator = previous;
        await repos.close();
      }
    });
  }
}
