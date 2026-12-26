// Pictures of the preview of a merge or a rebase in the real window, and the
// frames of its movements, written to build/pipeline/preview/. Windows fonts
// are required, so it skips on CI.
//
//   flutter test test/ui/merge_preview/preview_gallery_test.dart --concurrency=1
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/screenshot.dart';

Finder _sign(String name) =>
    find.byWidgetPredicate((w) => w is RefSign && w.decoration.name == name);

final _card = find.byType(PreviewCard);

Finder _inCard(String text) =>
    find.descendant(of: _card, matching: find.textContaining(text));

Finder _button(String verb) =>
    find.descendant(of: _card, matching: find.widgetWithText(AppButton, verb));

void main() {
  final skip = !windowFontsAvailable;
  setUpAll(() async {
    if (!skip) await loadWindowFonts();
  });

  void scene(
    String name,
    Size size,
    AppTheme theme,
    Future<void> Function(
      WidgetTester tester,
      AppWindow app,
      Future<void> Function(String shot) shoot,
    )
    play, {
    double textScale = 1,
    void Function(PreviewRepo repo)? prepare,
  }) {
    testWidgets(
      name,
      (tester) async {
        final previousComparator = goldenFileComparator;
        goldenFileComparator = PipelineScreenshotComparator('preview');
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        debugDisableShadows = false;
        final repo = PreviewRepo.create();
        prepare?.call(repo);
        try {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final app = await AppWindow.open(
            tester,
            size: size,
            theme: theme,
            repoPath: repo.path,
          );
          await app.waitFor(_sign(PreviewRepo.wind));
          await play(tester, app, (shot) async {
            await app.applySystemFonts();
            await expectLater(
              find.byType(GitOpenApp),
              matchesGoldenFile('${name}_$shot.png'),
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

  Future<TestGesture> lift(WidgetTester tester) async {
    final mouse = await tester.startGesture(
      tester.getCenter(_sign(PreviewRepo.wind)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveBy(const Offset(8, 4));
    await tester.pump(const Duration(milliseconds: 20));
    return mouse;
  }

  Future<void> cards(
    WidgetTester tester,
    AppWindow app,
    Future<void> Function(String shot) shoot,
  ) async {
    final mouse = await lift(tester);
    await mouse.moveTo(tester.getCenter(_sign('v2.4.0')) + const Offset(20, 4));
    await tester.pump(const Duration(milliseconds: 20));
    await shoot('1_cannot');
    await mouse.moveTo(
      tester.getCenter(_sign('main').first) + const Offset(14, 14),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await shoot('2_over');
    await mouse.up();
    await app.waitFor(_inCard('No conflicts expected'));
    await shoot('3_merge');
    await app.tap(find.descendant(of: _card, matching: find.text('Rebase')));
    await app.waitFor(_inCard('1 conflict expected'));
    await shoot('4_rebase');
    await app.tap(find.descendant(of: _card, matching: find.text('Merge')));
    await app.waitFor(_inCard('No conflicts expected'));
    await app.tap(_button('Merge'));
    await app.waitFor(find.text('Merged feature/wind-rose into main'));
    await shoot('5_merged');
  }

  for (final size in const [
    Size(1000, 700),
    Size(1440, 900),
    Size(2200, 1200),
  ]) {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      scene('${size.width.round()}_${theme.name}', size, theme, cards);
    }
  }

  // The card opened with the keys, where the branch is chosen, at its fullest.
  for (final (size, scale) in const [
    (Size(1440, 900), 1.0),
    (Size(1000, 700), 1.3),
  ]) {
    scene(
      'keys_${size.width.round()}_${(scale * 100).round()}',
      size,
      AppTheme.light,
      (tester, app, shoot) async {
        await app.press(LogicalKeyboardKey.keyP, control: true);
        await tester.enterText(find.byType(TextField).last, 'merge or move');
        await app.settle();
        await app.press(LogicalKeyboardKey.enter);
        await app.waitFor(_inCard('No conflicts expected'));
        await app.tap(find.byTooltip('Swap the branches'));
        await app.waitFor(_inCard('No conflicts expected'));
        await app.tap(
          find.descendant(of: _card, matching: find.text('Rebase')),
        );
        await app.waitFor(_inCard('1 conflict expected'));
        await shoot('rebase');
      },
      textScale: scale,
    );
  }

  // What the Git settings of the person change.
  for (final theme in [AppTheme.light, AppTheme.dark]) {
    scene(
      'settings_${theme.name}',
      const Size(1000, 700),
      theme,
      (tester, app, shoot) async {
        final mouse = await lift(tester);
        await mouse.moveTo(tester.getCenter(_sign('main').first));
        await tester.pump(const Duration(milliseconds: 20));
        await mouse.up();
        await app.waitFor(_inCard('main has its own merge options'));
        await shoot('merge');
        await app.tap(
          find.descendant(of: _card, matching: find.text('Rebase')),
        );
        await app.waitFor(_inCard('1 conflict expected'));
        await shoot('rebase');
      },
      textScale: 1.3,
      prepare: (repo) => repo
        ..git(['config', 'branch.main.mergeOptions', '--no-commit -X ours'])
        ..git(['config', 'rebase.updateRefs', 'true'])
        ..git(['branch', 'feature/sectors', '${PreviewRepo.wind}~1'])
        ..git(['branch', 'feature/sensor', '${PreviewRepo.wind}~2']),
    );
  }

  scene('film', const Size(1440, 900), AppTheme.light, (
    tester,
    app,
    shoot,
  ) async {
    var frame = 0;
    Future<void> film(int frames, int milliseconds) async {
      for (var i = 0; i < frames; i++) {
        await shoot('${frame++}'.padLeft(2, '0'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump(Duration(milliseconds: milliseconds));
      }
    }

    /// Lets git answer without letting the interface move on.
    Future<void> answer(bool Function() came) async {
      for (var i = 0; i < 600 && !came(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 1));
      }
    }

    int previews() => find.text('preview').evaluate().length;

    final mouse = await lift(tester);
    final from = tester.getCenter(_sign(PreviewRepo.wind));
    final to = tester.getCenter(_sign('main').first) + const Offset(14, 10);
    for (final t in const [0.2, 0.6, 1.0]) {
      await mouse.moveTo(Offset.lerp(from, to, t)! + Offset(46 * (1 - t), 0));
      await film(1, 16);
    }
    await mouse.up();
    await answer(() => previews() == 1);
    await film(4, 115);
    await app.waitFor(_inCard('No conflicts expected'));
    await tester.tap(find.descendant(of: _card, matching: find.text('Rebase')));
    await answer(() => previews() == 3);
    await film(4, 115);
    await app.waitFor(_inCard('1 conflict expected'));
    await tester.tap(find.descendant(of: _card, matching: find.text('Merge')));
    await app.waitFor(_inCard('No conflicts expected'));
    await tester.tap(_button('Merge'));
    await answer(() => previews() == 0);
    await film(4, 115);
    await app.waitFor(find.text('Merged feature/wind-rose into main'));
    await film(1, 0);
  });
}
