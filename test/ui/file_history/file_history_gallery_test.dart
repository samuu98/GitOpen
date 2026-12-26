// Pictures of the history of a file over a throwaway repository, and a strip of
// the cursor being dragged, written to build/pipeline/file_history/. Windows
// fonts are required, so it skips on CI.
//
//   flutter test test/ui/file_history/file_history_gallery_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/file_history/blame_pane.dart';
import 'package:gitopen/ui/file_history/file_history_view.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/screenshot.dart';

/// Each line of the file, with the first version that has it and the first one
/// that does not.
const _rose = [
  ('export function windRose(samples) {', 0, 9),
  ('  const buckets = new Array(8).fill(0);', 0, 3),
  ('  const buckets = new Array(16).fill(0);', 3, 9),
  ('  for (const s of samples) {', 0, 9),
  ('    const i = Math.round(s.degrees / 45) % 8;', 0, 3),
  ('    const i = Math.round(s.degrees / 22.5) % 16;', 3, 9),
  ('    if (s.speed < CALM) continue;', 4, 9),
  ('    buckets[i] += s.speed;', 0, 2),
  ('    buckets[i] += toKnots(s.speed);', 2, 9),
  ('  }', 0, 9),
  ('  const top = Math.max(...buckets);', 1, 9),
  ('  return buckets;', 0, 1),
  ('  return buckets.map((b) => b / top);', 1, 5),
  ('  const calm = samples.filter((s) => s.speed < CALM).length;', 5, 9),
  ('  return { spokes: buckets.map((b) => b / top), calm };', 5, 9),
  ('}', 0, 9),
];

const _commits = [
  ('Nora Lindqvist', '2025-12-15', 'Add the wind sensor'),
  ('Ivo Marchetti', '2025-12-16', 'Scale the rose to its longest spoke'),
  ('Nora Lindqvist', '2025-12-17', 'Show wind in knots'),
  ('Nora Lindqvist', '2025-12-19', 'Count wind in sixteen sectors'),
  ('Teresa Okafor', '2025-12-20', 'Leave calm samples out'),
  ('Nora Lindqvist', '2025-12-22', 'Report how often it is calm'),
];

Future<void> _record(
  String dir,
  String author,
  String date,
  String message,
) async {
  await git(dir, ['add', '-A']);
  await git(dir, [
    '-c',
    'user.name=$author',
    '-c',
    'user.email=${author.split(' ').first.toLowerCase()}@example.org',
    'commit',
    '-q',
    '--date=${date}T10:30:00+01:00',
    '-m',
    message,
  ]);
}

Future<Directory> _repository() async {
  final root = Directory.systemTemp.createTempSync('gitopen_demo_');
  final dir = '${root.path}/meridian';
  Directory(dir).createSync();
  await git(dir, ['init', '-q', '-b', 'main']);
  await git(dir, ['config', 'core.autocrlf', 'false']);
  for (final (i, (author, date, message)) in _commits.indexed) {
    // The third version gives the file its name.
    final name = i < 2 ? 'src/wind/compass.ts' : 'src/wind/rose.ts';
    if (i == 2) await git(dir, ['mv', 'src/wind/compass.ts', name]);
    write(
      dir,
      name,
      [
        for (final (line, from, to) in _rose)
          if (from <= i && i < to) '$line\n',
      ].join(),
    );
    write(
      dir,
      'src/wind/sectors.ts',
      'export const SECTORS = ${i < 3 ? 8 : 16};\n// $i\n',
    );
    if (i.isOdd) write(dir, 'docs/wind.md', '# Wind\n\nRevision $i\n');
    await _record(dir, author, date, message);
  }
  for (var i = 0; i < 90; i++) {
    write(
      dir,
      'src/limits.ts',
      [
        for (var line = 0; line < 60; line++)
          'export const LIMIT_$line = ${(i + line) ~/ 7 * 3 + line};\n',
      ].join(),
    );
    await _record(
      dir,
      _commits[i % 5].$1,
      '2025-${1 + i ~/ 9}-${1 + i % 9 * 3}',
      'Tune limit $i',
    );
  }
  // Something that is in no commit.
  write(dir, 'src/wind/rose.ts', '${read(dir, 'src/wind/rose.ts')}// Todo\n');
  return root;
}

Future<void> _open(AppWindow app, String file) async {
  await app.waitFor(find.byType(GraphMap));
  await app.press(LogicalKeyboardKey.digit2, control: true);
  if (find.textContaining(file).evaluate().isEmpty) {
    await app.settle();
  }
  await app.rightClick(find.textContaining(file));
  await app.tap(find.text('File history'));
  await app.waitFor(find.byType(VersionRuler));
}

void main() {
  final skip = !windowFontsAvailable;
  Directory? root;

  setUpAll(() async {
    if (skip) return;
    await loadWindowFonts();
    root = await _repository();
  });
  tearDownAll(() {
    try {
      root?.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      // Git may still be closing.
      stderr.writeln('repository not removed: $e');
    }
  });

  void scene(
    String name,
    Size size,
    Future<void> Function(AppWindow app, Future<void> Function(String) shoot)
    run, {
    double textScale = 1,
  }) {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      testWidgets(
        '${name}_${theme.name}_${size.width.toInt()}',
        (tester) async {
          final previousComparator = goldenFileComparator;
          goldenFileComparator = PipelineScreenshotComparator('file_history');
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          debugDisableShadows = false;
          // Overflows are reported in the log and stay visible in the PNG.
          final previousOnError = FlutterError.onError;
          FlutterError.onError = (details) {
            if (details.exceptionAsString().contains('overflowed by')) {
              debugPrint('OVERFLOW $name: $details');
            } else {
              previousOnError?.call(details);
            }
          };
          try {
            tester.platformDispatcher.textScaleFactorTestValue = textScale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final app = await AppWindow.open(
              tester,
              size: size,
              theme: theme,
              repoPath: '${root!.path}/meridian',
            );
            await run(app, (shot) async {
              await app.applySystemFonts();
              await expectLater(
                find.byType(GitOpenApp),
                matchesGoldenFile(
                  '${shot}_${theme.name}_${size.width.toInt()}.png',
                ),
              );
            });
            await app.close();
          } finally {
            FlutterError.onError = previousOnError;
            debugDefaultTargetPlatformOverride = null;
            debugDisableShadows = true;
            goldenFileComparator = previousComparator;
          }
        },
        skip: skip,
        timeout: const Timeout(Duration(minutes: 3)),
      );
    }
  }

  for (final size in const [
    Size(1000, 700),
    Size(1440, 900),
    Size(2200, 1200),
  ]) {
    scene('history', size, (app, shoot) async {
      await _open(app, 'rose.ts');
      await app.press(LogicalKeyboardKey.arrowLeft);
      await app.press(LogicalKeyboardKey.arrowLeft);
      await app.waitFor(find.text('Version 4 of 6'));
      await shoot('history');
      await app.tap(find.text('Compare with now'));
      await app.waitFor(find.text('Back to the code'));
      expect(find.byTooltip(RegExp('^Blame is about one')), findsOneWidget);
      expect(
        app.tester.widget<Switch>(find.byType(Switch)).onChanged,
        isNull,
      );
      await shoot('compare');
      await app.press(LogicalKeyboardKey.escape);
      await app.tap(find.byType(Switch));
      await app.waitFor(find.byType(BlamePane));
      await shoot('blame');
      await app.tap(find.byType(Switch));
      await app.press(LogicalKeyboardKey.home);
      await app.press(LogicalKeyboardKey.arrowRight);
      await app.press(LogicalKeyboardKey.arrowRight);
      await shoot('renamed');
      await app.tap(find.text('Bring this version back'));
      await app.waitFor(find.text('Replace what the file holds now?'));
      await shoot('bring_back');
    });
  }
  scene('large_text', const Size(1000, 700), (app, shoot) async {
    await _open(app, 'rose.ts');
    await shoot('large_text');
  }, textScale: 1.3);

  scene('strip', const Size(1440, 900), (app, shoot) async {
    final tester = app.tester;
    await _open(app, 'rose.ts');
    await app.press(LogicalKeyboardKey.home);
    await app.waitFor(find.text('Version 1 of 6'));
    final ruler = tester.getRect(find.byType(VersionRuler));
    final view = tester.getRect(find.byType(FileHistoryView));
    final area = Rect.fromLTRB(view.left, view.top, view.right, view.bottom);
    var root = tester.renderObject(find.byType(GitOpenApp));
    while (!root.isRepaintBoundary) {
      root = root.parent!;
    }
    // From the second version to the fifth, in a third of a second.
    final step = (ruler.width - 158 - 28) / 6;
    double x(double version) => ruler.left + 158 + 14 + step * version;
    final gesture = await tester.startGesture(
      Offset(x(1.1), ruler.bottom - 60),
    );
    final shots = <ui.Image>[];
    for (var i = 0; i < 12; i++) {
      if (i < 7) {
        await gesture.moveTo(Offset(x(1.1 + i * 0.5), ruler.bottom - 60));
      }
      if (i == 8) await gesture.up();
      await tester.pump(const Duration(milliseconds: 48));
      // The one way to the picture of the whole window.
      final layer = root.debugLayer! as OffsetLayer;
      shots.add(
        (await tester.runAsync(() => layer.toImage(root.paintBounds)))!,
      );
    }
    const scale = 0.5;
    final cell = area.size * scale;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawColor(Colors.black, BlendMode.src);
    for (final (i, shot) in shots.indexed) {
      canvas.drawImageRect(
        shot,
        area,
        Offset(i % 3 * (cell.width + 6), i ~/ 3 * (cell.height + 6)) & cell,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
    final strip = await tester.runAsync(
      () => recorder.endRecording().toImage(
        (cell.width * 3 + 12).ceil(),
        (cell.height * 4 + 18).ceil(),
      ),
    );
    final theme = Theme.of(tester.element(find.byType(VersionRuler)));
    await tester.runAsync(() async {
      final png = await strip!.toByteData(format: ui.ImageByteFormat.png);
      PipelineScreenshotComparator('file_history').fileFor(
          'strip_${theme.brightness.name}.png',
        )
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(png!.buffer.asUint8List());
    });
  });
}
