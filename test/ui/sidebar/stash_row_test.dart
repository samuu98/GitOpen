import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/sidebar/stash_row.dart';
import 'package:gitopen/ui/working_copy/diff_preview_pane.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/changes_window.dart' show throwawayRepo;
import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/screenshot.dart';
import '../../_helpers/send_screenshot.dart';

void main() {
  setUpAll(loadAppFonts);

  Future<void> apply(WidgetTester tester, {required bool dialog}) async {
    final repo = await throwawayRepo(tester, {'notes.txt': 'original\n'});
    await tester.runAsync(() async {
      sandbox.write(repo.path, 'notes.txt', 'stashed\n');
      await sandbox.git(repo.path, ['stash', 'push', '-m', 'notes']);
      await sandbox.commit(repo.path, {'notes.txt': 'committed\n'});
    });
    final app = await AppWindow.open(
      tester,
      size: const Size(800, 600),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    try {
      app.container.read(mainViewProvider.notifier).state = MainView.activity;
      app.container.read(drawerSectionRequestProvider.notifier).state =
          DrawerSection.stashes;
      app.container.read(branchDrawerRequestProvider.notifier).state = true;
      if (dialog) {
        await app.tap(find.byType(StashRow));
      } else {
        await app.rightClick(find.byType(StashRow));
      }
      await app.tap(find.text('Apply'));
      await app.waitFor(find.byTooltip('Dismiss'), brief: true);
      expect(app.container.read(branchDrawerOpenProvider), isFalse);
      final solve = find.text('Solve conflicts');
      if (dialog) {
        final inside = find.descendant(
          of: find.byType(AppDialog),
          matching: solve,
        );
        expect(inside, findsOneWidget);
        await app.tap(inside);
        expect(find.byType(AppDialog), findsNothing);
      } else {
        await app.tap(solve);
      }
      expect(app.container.read(mainViewProvider), MainView.changes);
      await app.waitFor(find.textContaining('notes.txt'));
    } finally {
      await app.close();
    }
  }

  testWidgets(
    'Apply closes Branches and offers the conflict editor',
    (tester) => apply(tester, dialog: false),
  );
  testWidgets(
    'Apply offers the conflict editor inside Stashes',
    (tester) => apply(tester, dialog: true),
  );

  testWidgets('a drawer stash opens its own diff after the list moves', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'notes.txt': 'original\n'});
    Future<void> stash(String text) async {
      await tester.runAsync(() async {
        sandbox.write(repo.path, 'notes.txt', '$text\n');
        await sandbox.git(repo.path, ['stash', 'push', '-m', text]);
      });
    }

    await stash('older work');
    await stash('latest work');
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    app.container.read(drawerSectionRequestProvider.notifier).state =
        DrawerSection.stashes;
    app.container.read(branchDrawerRequestProvider.notifier).state = true;
    final row = find.byWidgetPredicate(
      (w) => w is StashRow && w.stash.message.contains('older work'),
    );
    await app.waitFor(row);
    const name = 'older work — main — stash@{1}';
    expect(find.text(name), findsOneWidget);
    expect(find.byTooltip(name), findsOneWidget);
    await stash('meanwhile');
    await tester.tap(row);
    await app.waitFor(find.byType(AppDialog));
    expect(find.byType(AppDialog), findsOneWidget);
    final patch = find.descendant(
      of: find.byType(AppDialog),
      matching: find.byType(HunkBlock),
    );
    await app.waitFor(patch);
    await captureWindow('stashes');
    // The drawer behind it may have read the list again already.
    expect(
      find.descendant(
        of: find.byType(AppDialog),
        matching: find.byTooltip('older work — main — stash@{2}'),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<HunkBlock>(patch).hunk.lines.map((l) => l.content),
      contains('older work'),
    );
    await app.close();
  });
}
