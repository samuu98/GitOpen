@TestOn('windows')
@Timeout(Duration(minutes: 5))
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/demo_repo.dart';
import '../../_helpers/screenshot.dart';

const _sizes = [Size(1000, 700), Size(1440, 900), Size(2200, 1200)];

Finder _keep(int side) => find.descendant(
  of: find.byType(ConflictSideCard).at(side),
  matching: find.byType(AppButton),
);

/// Both sides kept, as in the approved mockup.
Future<void> _both(AppWindow app) async {
  await app.waitFor(find.byType(ConflictSideCard));
  await app.tap(_keep(0));
  await app.tap(_keep(1));
}

/// Pictures of the conflict view in the real window, for review.
void main() {
  setUpAll(loadWindowFonts);

  final repos = <String, DemoRepo>{};
  tearDownAll(() {
    for (final repo in repos.values) {
      repo.dispose();
    }
  });

  Future<void> nothing(AppWindow app) =>
      app.waitFor(find.byType(ConflictSideCard));
  Future<void> skip(AppWindow app) => app.tap(find.text('Skip for now'));

  for (final (name, kind, scene) in [
    ('merge', 'merge', _both),
    ('merge_open', 'merge', nothing),
    ('rebase', 'rebase', _both),
    ('cherry_pick', 'cherry-pick', _both),
    ('revert', 'revert', nothing),
    ('stash', 'stash', nothing),
    (
      'image',
      'others',
      (AppWindow app) async {
        await nothing(app);
        await app.tap(_keep(1));
      },
    ),
    (
      'link',
      'others',
      (AppWindow app) async {
        await nothing(app);
        await skip(app);
        await app.waitFor(find.textContaining('Link to'));
      },
    ),
    (
      'deleted',
      'others',
      (AppWindow app) async {
        await nothing(app);
        await skip(app);
        await skip(app);
        await app.waitFor(find.text('Deleted here'));
        await app.tap(_keep(0));
      },
    ),
    (
      'abort',
      'rebase',
      (AppWindow app) async {
        await nothing(app);
        await app.tap(find.text('Abort rebase'));
      },
    ),
  ]) {
    for (final (size, scale) in [
      for (final size in _sizes) (size, 1.0),
      (const Size(1000, 700), 1.3),
    ]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final shot =
            '${name}_${theme.name}_${size.width.toInt()}'
            '${scale == 1 ? '' : '_large_text'}';
        testWidgets(shot, (tester) async {
          final previousComparator = goldenFileComparator;
          goldenFileComparator = PipelineScreenshotComparator('conflicts');
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          debugDisableShadows = false;
          try {
            final repo = repos[kind] ??= switch (kind) {
              'others' => DemoRepo.inConflictWithoutTexts(),
              _ => DemoRepo.inConflict(by: kind),
            };
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final app = await AppWindow.open(
              tester,
              size: size,
              theme: theme,
              repoPath: repo.path,
            );
            await scene(app);
            await app.applySystemFonts();
            await expectLater(
              find.byType(GitOpenApp),
              matchesGoldenFile('$shot.png'),
            );
            await app.close();
          } finally {
            debugDefaultTargetPlatformOverride = null;
            debugDisableShadows = true;
            goldenFileComparator = previousComparator;
          }
        }, skip: !windowFontsAvailable);
      }
    }
  }
}
