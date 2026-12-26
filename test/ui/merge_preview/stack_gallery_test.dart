// Pictures of stacked branches in the real window, over invented data, written
// to build/pipeline/stack/. Windows fonts are required, so it skips on CI.
//
//   flutter test test/ui/merge_preview/stack_gallery_test.dart --concurrency=1
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/stack_card.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/stack_pulls.dart';
import '../../_helpers/stack_repo.dart';

typedef _Shoot = Future<void> Function(String shot);

Finder _sign(String name) =>
    find.byWidgetPredicate((w) => w is RefSign && w.decoration.name == name);

final _card = find.byType(StackCard);

Finder _inCard(String text) =>
    find.descendant(of: _card, matching: find.textContaining(text));

Future<void> _openCard(WidgetTester tester, AppWindow app) async {
  await app.press(LogicalKeyboardKey.keyP, control: true);
  await tester.enterText(find.byType(TextField).last, 'update the stack');
  await app.settle();
  await app.press(LogicalKeyboardKey.enter);
}

Future<void> _update(AppWindow app) => app.tap(
  find.descendant(
    of: _card,
    matching: find.widgetWithText(AppButton, 'Update'),
  ),
);

Future<void> _stack(WidgetTester tester, AppWindow app, _Shoot shoot) async {
  await app.waitFor(
    find.descendant(
      of: _sign(PreviewRepo.wind),
      matching: find.textContaining('↓2'),
    ),
  );
  await shoot('graph');
  await app.rightClick(_sign('feature/export'));
  await app.tap(find.text('More'));
  await app.waitFor(find.text('Remove parent'));
  await shoot('menu');
  await app.press(LogicalKeyboardKey.escape);
  await app.press(LogicalKeyboardKey.keyB, control: true);
  await app.waitFor(find.text('Stack on main'));
  await shoot('list');
  await app.press(LogicalKeyboardKey.keyB, control: true);
  await app.press(LogicalKeyboardKey.keyP, control: true);
  await tester.enterText(find.byType(TextField).last, 'new branch');
  await app.settle();
  await app.press(LogicalKeyboardKey.enter);
  await app.waitFor(find.text('On top of feature/alerts'));
  await shoot('new_branch');
  await app.press(LogicalKeyboardKey.escape);
  await _openCard(tester, app);
  await app.waitFor(_inCard('No conflicts expected'));
  await shoot('card');
  await _update(app);
  await app.waitFor(find.text('Push 3 branches…'));
  await shoot('push');
  await app.tap(find.text('Push 3 branches…'));
  await shoot('push_confirm');
}

Future<void> _clash(WidgetTester tester, AppWindow app, _Shoot shoot) async {
  await _openCard(tester, app);
  await app.waitFor(_inCard('1 conflict expected'));
  await shoot('card_conflict');
  await _update(app);
  await app.waitFor(find.textContaining('The update stopped at'));
  await shoot('stopped');
}

Future<void> _dropped(WidgetTester tester, AppWindow app, _Shoot shoot) async {
  await _openCard(tester, app);
  await app.waitFor(_inCard('No conflicts expected'));
  expect(_inCard('Keeps 1 commit that main no longer has'), findsOneWidget);
  expect(_inCard('rewrites 5 commits'), findsOneWidget);
  await shoot('card_keeps');
  await app.tap(_inCard('Leave it out'));
  expect(_inCard('rewrites 4 commits'), findsOneWidget);
  await shoot('card_leaves_out');
}

Future<void> _refused(WidgetTester tester, AppWindow app, _Shoot shoot) async {
  await _openCard(tester, app);
  await app.waitFor(_inCard('is checked out in'));
  await shoot('card_refused');
  await app.press(LogicalKeyboardKey.escape);
  await app.rightClick(_sign('feature/export'));
  await app.tap(find.text('More'));
  await app.tap(find.text('Change parent (feature/alerts)…'));
  await app.waitFor(find.byType(AppDialog));
  await shoot('parent');
}

Future<void> _pulls(WidgetTester tester, AppWindow app, _Shoot shoot) async {
  app.container.read(mainViewProvider.notifier).state = MainView.github;
  await app.tap(find.text('Create PR'));
  await shoot('new_pull');
  await app.press(LogicalKeyboardKey.escape);
  await app.tap(find.text(StackPulls.title));
  await app.waitFor(find.text('Change base to main'));
  await shoot('retarget');
}

void main() {
  final skip = !windowFontsAvailable;
  setUpAll(() async {
    if (!skip) await loadWindowFonts();
  });

  for (final (name, play) in [
    ('stack', _stack),
    ('clash', _clash),
    ('dropped', _dropped),
    ('refused', _refused),
    ('pulls', _pulls),
  ]) {
    for (final (size, theme, scale) in [
      for (final size in const [Size(1000, 700), Size(1440, 900)])
        for (final theme in [AppTheme.light, AppTheme.dark]) (size, theme, 1.0),
      (const Size(1000, 700), AppTheme.light, 1.3),
    ]) {
      final where = [
        theme.name,
        '${size.width.toInt()}',
        if (scale != 1) '${(scale * 100).toInt()}',
      ].join('_');
      testWidgets(
        '${name}_$where',
        (tester) async {
          final previousComparator = goldenFileComparator;
          goldenFileComparator = PipelineScreenshotComparator('stack');
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          debugDisableShadows = false;
          final repo = StackRepo.create(clash: name == 'clash');
          if (name == 'dropped') {
            // As if the first commit of the branch had been on main.
            final first = repo.git([
              'rev-list',
              '--max-count=1',
              '--skip=2',
              PreviewRepo.wind,
            ]);
            repo.standOn(PreviewRepo.wind, 'main', first);
          }
          if (name == 'refused') {
            repo.git(['worktree', 'add', '-q', '../other', 'feature/export']);
          }
          if (name == 'pulls') {
            repo.git([
              'config',
              'remote.origin.url',
              'https://github.com/meridian/station',
            ]);
          }
          try {
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final app = await AppWindow.open(
              tester,
              size: size,
              theme: theme,
              repoPath: repo.path,
              gitHub: name != 'pulls'
                  ? null
                  : (StackPulls()
                      ..merged = {
                        PreviewRepo.wind: (number: 41, base: 'main'),
                      }),
              overrides: [
                if (name == 'pulls')
                  repoActiveProfileProvider.overrideWith(
                    (_, _) async => stackAccount,
                  ),
              ],
            );
            await app.waitFor(_sign('feature/export'));
            await play(tester, app, (shot) async {
              await app.applySystemFonts();
              await expectLater(
                find.byType(GitOpenApp),
                matchesGoldenFile('${shot}_$where.png'),
              );
            });
            await app.close();
          } finally {
            debugDefaultTargetPlatformOverride = null;
            debugDisableShadows = true;
            goldenFileComparator = previousComparator;
            repo.delete();
          }
        },
        skip: skip,
        timeout: const Timeout(Duration(minutes: 5)),
      );
    }
  }
}
