import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/app_settings.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/stack_repo.dart';

void main() {
  setUpAll(loadWindowFonts);

  testWidgets('only unpublished branches without an upstream get a mark', (
    tester,
  ) async {
    final repo = StackRepo.create()
      ..git(['branch', 'shared', 'origin/main~1'])
      ..git(['switch', '-q', '--no-track', '-c', 'private'])
      ..commit('Test', 'Local work', {'local.txt': 'draft\n'})
      ..git(['branch', 'tracking'])
      ..git(['branch', '--set-upstream-to=origin/main', 'tracking']);
    addTearDown(repo.delete);
    final app = await AppWindow.open(
      tester,
      size: const Size(1100, 850),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.press(LogicalKeyboardKey.keyB, control: true);
    await app.waitFor(find.text('tracking'));
    expect(find.text('shared'), findsWidgets);
    const words = 'Only on this computer';
    await app.waitFor(find.byTooltip(words));
    expect(find.byTooltip(words), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(words)), findsWidgets);
    expect(
      find.ancestor(
        of: find.byTooltip(words),
        matching: find.widgetWithText(Row, 'private'),
      ),
      findsWidgets,
    );
    await app.close();
  });
}
