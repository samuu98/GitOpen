// Screenshots of Changes over a demo repository, written to
// build/pipeline/changes/. Windows fonts are required, so it skips on CI.
//
//   flutter test test/ui/working_copy/changes_gallery_test.dart --concurrency=1
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/file_list_mode_toggle.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/sheet_lines.dart';
import 'package:gitopen/ui/working_copy/taken_lines.dart';
import 'package:gitopen/ui/working_copy/working_copy_panel.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/changes_window.dart';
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

Finder get _lines => find.byType(SheetLines);

/// Clicks the start of [line]: its middle may be past the edge of the sheet.
Future<void> _take(AppWindow app, String line) => app.tester.tapAt(
  app.tester.getTopLeft(find.textContaining(line)) + const Offset(10, 8),
);

/// Stops [dir] in a merge, with one conflict to solve and one file deleted by
/// the other side.
Future<void> _conflict(String dir) async {
  Future<void> git(List<String> args) => sandbox.git(dir, args);
  await git(['checkout', '-q', '--', '.']);
  await git(['checkout', '-q', '-b', 'calm']);
  await git(['rm', '-q', 'src/wind/old-rose.ts']);
  await sandbox.commit(dir, {
    'src/units.ts': 'export const CALM = 0.3;\n',
  }, 'Lower the calm');
  await git(['checkout', '-q', 'feature/wind-rose']);
  await sandbox.commit(dir, {
    'src/units.ts': 'export const CALM = 0.8;\n',
    'src/wind/old-rose.ts': "export const drawRose = () => 'rose';\n",
  }, 'Raise the calm');
  try {
    await git(['merge', '-q', 'calm']);
  } on Object {
    // It stops in the conflicts.
  }
  sandbox.write(
    dir,
    'src/station/panel.vue',
    _after['src/station/panel.vue']!,
  );
}

Future<void> _manyFiles(String dir) async {
  String path(int i) => 'src/sector${'${i ~/ 100}'.padLeft(2, '0')}/s$i.ts';
  for (var i = 0; i < 5000; i++) {
    sandbox.write(dir, path(i), 'export const speed = $i;\n');
  }
  await sandbox.git(dir, ['add', 'src']);
  await sandbox.git(dir, ['commit', '-q', '-m', 'Every sector']);
  for (var i = 0; i < 5000; i++) {
    sandbox.write(
      dir,
      path(i),
      'export const speed = ${i * 2};\nexport const calm = ${i.isEven};\n',
    );
  }
}

Future<void> _open(AppWindow app) async {
  app.container.read(mainViewProvider.notifier).state = MainView.changes;
  await app.waitFor(find.byType(SheetFileHeader));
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
    Future<void> Function(String dir)? change,
    List<Override> overrides = const [],
  }) => testWidgets(
    name,
    (tester) async {
      final repo = await _meridian(tester);
      if (change != null) await tester.runAsync(() => change(repo));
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
          overrides: overrides,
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
    await app.waitFor(_lines);
    // The line each of the first two replaces goes along.
    for (final line in [
      'const buckets = new Array(16)',
      '/ 22.5) % 16;',
      'if (s.speed < CALM)',
    ]) {
      // Only what is near the screen is built.
      while (find.textContaining(line).evaluate().isEmpty) {
        final sheet = Scrollable.of(
          app.tester.element(find.byType(SheetFileHeader).first),
        ).position;
        expect(sheet.extentAfter, greaterThan(0), reason: line);
        sheet.jumpTo(math.min(sheet.maxScrollExtent, sheet.pixels + 200));
        await app.settle();
      }
      await app.tester.ensureVisible(find.textContaining(line));
      await app.tester.pump();
      await _take(app, line);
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

  for (final theme in [AppTheme.light, AppTheme.dark]) {
    for (final size in const [Size(1000, 700), Size(1440, 900)]) {
      final on = '${size.width.toInt()}_${theme.name}';
      scene(
        'add_$on',
        size,
        theme,
        (app) async {
          final tester = app.tester;
          Finder stop(String summary) => find.byWidgetPredicate(
            (widget) => widget is ChainStop && widget.commit.summary == summary,
          );
          await app.waitFor(stop('Group wind samples'));
          await app.waitFor(find.textContaining('lines taken'));
          final drag = await tester.startGesture(
            tester.getTopLeft(find.byType(TakenLines)) + const Offset(60, 20),
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveBy(const Offset(0, 40));
          await tester.pump();
          await drag.moveTo(tester.getCenter(stop('Group wind samples')));
          await app.settle();
          await _shoot(app, 'add_drag_$on');
          await drag.up();
          await app.waitFor(find.text('No conflicts expected'));
          await app.settle();
          await _shoot(app, 'add_card_$on');
          await tester.tap(find.widgetWithText(AppButton, 'Cancel'));
          await app.settle();
          await tester.tap(
            stop('Group wind samples'),
            buttons: kSecondaryButton,
          );
          await app.settle();
          await _shoot(app, 'add_menu_$on');
          await tester.tap(find.text('Show in History'));
          await app.settle();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await app.settle();
          await tester.enterText(find.byType(TextField).last, 'add what');
          await app.waitFor(find.textContaining('Add what is taken to “Group'));
          await app.settle();
          await _shoot(app, 'add_palette_$on');
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await app.waitFor(find.byType(PreviewCard));
        },
        change: (dir) => sandbox.git(dir, ['add', 'src/wind/rose.ts']),
      );
      scene(
        'add_conflict_$on',
        size,
        theme,
        (app) async {
          await app.waitFor(find.byType(ChainStop));
          await app.tester.tap(
            find.byType(ChainStop).last,
            buttons: kSecondaryButton,
          );
          await app.settle();
          await app.tester.tap(find.text('Add what is taken to this commit…'));
          await app.waitFor(find.textContaining('conflict expected'));
          await app.settle();
          await _shoot(app, 'add_conflict_$on');
          await app.tester.tap(find.widgetWithText(AppButton, 'Add'));
          await app.waitFor(find.byType(ConflictResolutionPanel));
          await app.settle();
          await _shoot(app, 'add_stopped_$on');
        },
        change: (dir) async {
          await sandbox.git(dir, ['branch', 'wind-calm', 'HEAD~1']);
          sandbox.write(dir, 'src/history.md', 'Read the averages of an hour');
          await sandbox.git(dir, ['add', 'src/history.md']);
        },
      );
      scene(
        'add_refused_$on',
        size,
        theme,
        (app) async {
          await app.waitFor(find.text('No remote to push to yet'));
          await app.tester.tap(
            find.byType(ChainStop).last,
            buttons: kSecondaryButton,
          );
          await app.settle();
          await app.tester.tap(find.text('Add what is taken to this commit…'));
          await app.waitFor(find.textContaining('comes after it'));
          await app.settle();
          await _shoot(app, 'add_refused_$on');
        },
        change: (dir) async {
          await sandbox.git(dir, ['remote', 'remove', 'origin']);
          await sandbox.git(dir, ['checkout', '-q', '-b', 'calm', 'HEAD~1']);
          await sandbox.commit(dir, {
            'docs/calm.md': 'Calm\n',
          }, 'Say what is calm');
          await sandbox.git(dir, ['checkout', '-q', 'feature/wind-rose']);
          await sandbox.git(dir, ['merge', '-q', '--no-edit', 'calm']);
          await sandbox.git(dir, ['add', 'src/units.ts']);
        },
      );
      scene('split_$on', size, theme, (app) async {
        await app.waitFor(_lines);
        app.container.read(diffViewModeProvider.notifier).state =
            DiffViewMode.sideBySide;
        await app.settle();
        await _take(app, '/ 22.5) % 16;');
        await app.settle();
        await _shoot(app, 'split_$on');
      });
      // The app has a page of its own for conflicts, which takes the place of
      // this one: the sheet is alone here.
      testWidgets('conflict_$on', (tester) async {
        final dir = await _meridian(tester);
        await tester.runAsync(() => _conflict(dir));
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final previousComparator = goldenFileComparator;
        goldenFileComparator = PipelineScreenshotComparator('changes');
        addTearDown(() => goldenFileComparator = previousComparator);
        final window = ChangesWindow.open(tester);
        await window.show(
          RepoLocation(RepoId.newId(), dir, 'meridian'),
          palette: theme == AppTheme.dark
              ? AppPalette.dark()
              : AppPalette.light(),
        );
        await window.untilShown(_lines);
        await expectLater(
          find.byType(WorkingCopyPanel),
          matchesGoldenFile('conflict_$on.png'),
        );
        await window.close();
      }, skip: skip);
      scene(
        'loading_$on',
        size,
        theme,
        (app) => _shoot(app, 'loading_$on'),
        overrides: [
          fileDiffsReaderProvider.overrideWithValue(
            (_, {required paths, required staged, cancel}) =>
                Completer<List<FileDiff>>().future,
          ),
        ],
      );
      scene('many_$on', size, theme, (app) async {
        await app.waitFor(_lines);
        final list = Scrollable.of(
          app.tester.element(_lines.first),
          axis: Axis.vertical,
        ).position;
        list.jumpTo(list.maxScrollExtent / 2);
        await app.tester.pump();
        await app.waitFor(find.textContaining('calm = '));
        await app.settle();
        await _shoot(app, 'many_$on');
      }, change: _manyFiles);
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
    await _take(app, 'toKnots = (ms');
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
