// Screenshots of Changes over a demo repository, written to
// build/pipeline/changes/. Windows fonts are required, so it skips on CI.
//
//   flutter test test/ui/working_copy/changes_gallery_test.dart --concurrency=1
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/file_list_mode_toggle.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/screenshot.dart';

const _before = {
  'src/wind/rose.ts': '''
import { CALM, toKnots } from '../units';

/** One petal for each sector, by the wind that came from it. */
export function windRose(samples: WindSample[]) {
  const buckets = new Array(8).fill(0);
  for (const s of samples) {
    const i = Math.round(s.degrees / 45) % 8;
    buckets[i] += s.speed;
  }
  return buckets;
}

export function strongest(rose: number[]) {
  return rose.indexOf(Math.max(...rose));
}

export const petals = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
''',
  'src/units.ts': '''
import type { Unit } from './types';

export const CALM = 0.5;

export const metres: Unit = 'm/s';
''',
  'src/station/panel.vue': '''
<section class="wind">
  <WindList :samples="samples" />
</section>
''',
  'src/wind/old-rose.ts': '''
export const drawRose = () => null;
''',
};

const _after = {
  'src/wind/rose.ts': '''
import { CALM, toKnots } from '../units';

/** One petal for each sector, by the wind that came from it. */
export function windRose(samples: WindSample[]) {
  const buckets = new Array(16).fill(0);
  for (const s of samples) {
    const i = Math.round(s.degrees / 22.5) % 16;
    if (s.speed < CALM) continue;
    buckets[i] += toKnots(s.speed);
  }
  return buckets;
}

export function strongest(rose: number[]) {
  return rose.indexOf(Math.max(...rose));
}

export const petals = ['N', 'NNE', 'NE', 'ENE', 'E', 'ESE', 'SE', 'SSE'];
''',
  'src/units.ts': '''
import type { Unit } from './types';

export const CALM = 0.5;
export const toKnots = (ms: number) => ms * 1.94384;
console.log('debug units');

export const metres: Unit = 'm/s';
''',
  'src/station/panel.vue': '''
<section class="wind">
  <WindRose :samples="samples" />
</section>
''',
  'docs/wind.md': '''
# Wind

The rose has sixteen sectors. Samples under half a metre per second are calm.
''',
};

/// The changes of the mockup, with the commits that wait to be pushed.
Future<String> _meridian(WidgetTester tester) async {
  final folder = Directory.systemTemp.createTempSync('gitopen_demo');
  addTearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows may still hold a file of the last command.
    }
  });
  final dir = '${folder.path}/meridian';
  final server = '${folder.path}/server.git';
  await tester.runAsync(() async {
    await sandbox.git(folder.path, ['init', '-q', '-b', 'main', dir]);
    await sandbox.git(folder.path, ['init', '-q', '--bare', server]);
    await sandbox.git(dir, ['config', 'user.name', 'Nora Lindqvist']);
    await sandbox.git(dir, ['config', 'user.email', 'nora@example.com']);
    await sandbox.git(dir, ['config', 'core.autocrlf', 'false']);
    await sandbox.commit(dir, _before, 'Start the station panel');
    await sandbox.git(dir, ['checkout', '-q', '-b', 'feature/wind-rose']);
    await sandbox.git(dir, ['remote', 'add', 'origin', server]);
    await sandbox.git(dir, ['push', '-q', '-u', 'origin', 'feature/wind-rose']);
    for (final message in [
      'Read the hourly averages',
      'Group wind samples',
      'Draw the wind rose',
    ]) {
      await sandbox.commit(dir, {'src/history.md': message}, message);
    }
  });
  for (final MapEntry(key: path, value: text) in _after.entries) {
    sandbox.write(dir, path, text);
  }
  File('$dir/src/wind/old-rose.ts').deleteSync();
  return dir;
}

Future<void> _shoot(AppWindow app, String name) async {
  await app.applySystemFonts();
  await expectLater(find.byType(GitOpenApp), matchesGoldenFile('$name.png'));
}

Finder get _lines => find.byType(SheetLineRow);

Future<void> _open(AppWindow app) async {
  app.container.read(mainViewProvider.notifier).state = MainView.changes;
  await app.waitFor(_lines);
}

void main() {
  final skip = !windowFontsAvailable;

  setUpAll(() async {
    if (!skip) await loadWindowFonts();
  });

  void scene(
    String name,
    Size size,
    AppTheme theme,
    Future<void> Function(AppWindow app) act, {
    double textScale = 1,
  }) => testWidgets(
    name,
    (tester) async {
      final repo = await _meridian(tester);
      final previousComparator = goldenFileComparator;
      goldenFileComparator = PipelineScreenshotComparator('changes');
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugDisableShadows = false;
      try {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final app = await AppWindow.open(
          tester,
          size: size,
          theme: theme,
          repoPath: repo,
        );
        await _open(app);
        await act(app);
        await app.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
        debugDisableShadows = true;
        goldenFileComparator = previousComparator;
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  Future<void> build(AppWindow app) async {
    for (final line in [
      'const buckets = new Array(8)',
      'const buckets = new Array(16)',
      '/ 45) % 8;',
      '/ 22.5) % 16;',
      'if (s.speed < CALM)',
    ]) {
      final row = find.ancestor(
        of: find.textContaining(line),
        matching: _lines,
      );
      await app.tester.ensureVisible(row);
      await app.tester.pump();
      // Not its middle: a long row goes on past the edge of the sheet.
      await app.tester.tapAt(
        app.tester.getTopLeft(row) + const Offset(60, 8),
      );
      await app.settle();
    }
    // Away from the keys, which mark where they are.
    await app.tester.enterText(
      find.descendant(
        of: find.byType(CommitBox),
        matching: find.byType(TextField),
      ),
      'Count wind in sixteen sectors\n\nEight sectors hid the sea breeze at '
      'coastal stations. Calm samples no longer count.',
    );
    await app.settle();
    await app.waitFor(_lines);
  }

  for (final theme in [AppTheme.light, AppTheme.dark]) {
    for (final size in const [
      Size(1000, 700),
      Size(1440, 900),
      Size(2200, 1200),
    ]) {
      final name = 'changes_${size.width.toInt()}_${theme.name}';
      scene(name, size, theme, (app) async {
        await build(app);
        await _shoot(app, name);
      });
    }
  }

  scene(
    'changes_1000_large_text',
    const Size(1000, 700),
    AppTheme.light,
    (app) async {
      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.tap(find.byTooltip('Keep open beside the content'));
      await build(app);
      await _shoot(app, 'changes_1000_large_text');
    },
    textScale: 1.3,
  );

  scene('changes_split_tree', const Size(1440, 900), AppTheme.light, (
    app,
  ) async {
    app.container.read(diffViewModeProvider.notifier).state =
        DiffViewMode.sideBySide;
    await app.tap(find.byType(FileListModeToggle));
    await build(app);
    await _shoot(app, 'changes_split_tree');
  });

  scene('changes_flight', const Size(1440, 900), AppTheme.light, (app) async {
    await app.tester.tapAt(
      app.tester.getTopLeft(
            find.ancestor(
              of: find.textContaining('toKnots = (ms'),
              matching: _lines,
            ),
          ) +
          const Offset(60, 8),
    );
    var at = 0;
    for (final step in [0, 60, 70, 70, 90, 80, 90, 240, 600]) {
      // The first frame starts the flight.
      await app.tester.pump(Duration(milliseconds: step));
      at += step;
      await _shoot(app, 'flight_${'$at'.padLeft(4, '0')}');
    }
    await app.settle();
  });

  scene('changes_level', const Size(1440, 900), AppTheme.light, (app) async {
    await app.tester.tap(find.textContaining('src/units.ts'));
    await app.tester.tap(find.textContaining('src/station/panel.vue'));
    await app.tester.tap(find.textContaining('docs/wind.md'));
    await app.tester.pump();
    var at = 0;
    // They land first, then the level rises.
    for (final step in [380, 100, 100, 100, 150, 150, 200, 200]) {
      await app.tester.pump(Duration(milliseconds: step));
      at += step;
      await _shoot(app, 'level_${'$at'.padLeft(4, '0')}');
    }
    await app.settle();
  });
}
