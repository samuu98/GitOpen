// Frame times while scrolling Changes, over a real repository with 5,000
// changed files and over one with 5,000 changed lines. Not a `_test` file, so
// CI and `flutter test` skip it. Run it by path:
//
//   flutter test test/ui/working_copy/changes_scroll_benchmark.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/sheet_lines.dart';
import 'package:gitopen/ui/working_copy/working_copy_panel.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/in_memory_db.dart';
import '../../_helpers/screenshot.dart';

const _count = 5000;
const _frames = 200;

String _stats(List<int> micros) {
  micros.sort();
  String at(double share) =>
      (micros[((micros.length - 1) * share).round()] / 1000).toStringAsFixed(1);
  return 'p50 ${at(.5)} ms, p95 ${at(.95)} ms, worst ${at(1)} ms';
}

void main() {
  setUpAll(loadAppFonts);

  final manyFiles = {
    for (var i = 0; i < _count; i++)
      'src/part${i ~/ 100}/file$i.ts': (
        'export const a = $i;\nexport const b = 1;\n',
        'export const a = $i;\nexport const b = 2;\nexport const c = 3;\n',
      ),
  };
  final manyLines = {
    'src/long.ts': (
      [for (var i = 0; i < _count; i++) 'export const v$i = $i;\n'].join(),
      [
        for (var i = 0; i < _count; i++)
          i.isEven
              ? 'export const v$i = $i;\n'
              : 'export const v$i = other(${i * 3});\n',
      ].join(),
    ),
  };

  for (final (name, files) in [('files', manyFiles), ('lines', manyLines)]) {
    testWidgets(
      '$_count changed $name',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1440, 900));
        final folder = Directory.systemTemp.createTempSync('gitopen-bench-');
        addTearDown(() {
          try {
            folder.deleteSync(recursive: true);
          } on FileSystemException {
            // Windows may still hold a file of the last command.
          }
        });
        final repo = RepoLocation(RepoId.newId(), folder.path, 'bench');
        await tester.runAsync(() async {
          await sandbox.git(repo.path, ['init', '-q', '-b', 'main']);
          await sandbox.identify(repo.path);
          await sandbox.git(repo.path, ['config', 'core.autocrlf', 'false']);
          for (final MapEntry(:key, :value) in files.entries) {
            sandbox.write(repo.path, key, value.$1);
          }
          await sandbox.git(repo.path, ['add', '.']);
          await sandbox.git(repo.path, ['commit', '-q', '-m', 'Start']);
        });
        for (final MapEntry(:key, :value) in files.entries) {
          sandbox.write(repo.path, key, value.$2);
        }
        final db = newInMemoryDb();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        container.read(activeWorkspaceIdProvider.notifier).state = repo.id;
        container
          ..listen(selectedFileProvider, (_, _) {})
          ..read(selectedFileProvider.notifier).state = name == 'lines'
              ? (path: files.keys.single, staged: false)
              : null;
        final opening = Stopwatch()..start();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                extensions: [
                  AppPalette.light(),
                  const AppSpacing.desktop(),
                  const AppRadii.desktop(),
                  const AppTypography.desktop(),
                  const AppMotion.standard(),
                ],
              ),
              home: Scaffold(
                body: RepaintBoundary(child: WorkingCopyPanel(repo: repo)),
              ),
            ),
          ),
        );

        ScrollableState? longest() {
          ScrollableState? found;
          for (final state in tester.stateList<ScrollableState>(
            find.byType(Scrollable),
          )) {
            if (state.position.axis != Axis.vertical ||
                !state.position.hasContentDimensions) {
              continue;
            }
            if (state.position.maxScrollExtent >
                (found?.position.maxScrollExtent ?? 20000)) {
              found = state;
            }
          }
          return found;
        }

        Future<void> until(String what, bool Function() ready) async {
          while (!ready()) {
            if (opening.elapsed > const Duration(minutes: 2)) fail('no $what');
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          debugPrint(
            'BENCH $name: $what in ${opening.elapsedMilliseconds} ms',
          );
        }

        await until('files', () => longest() != null);
        await until(
          'first lines',
          () => find.byType(SheetLines).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 1));

        final list = longest()!;
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find
              .ancestor(
                of: find.byType(WorkingCopyPanel),
                matching: find.byType(RepaintBoundary),
              )
              .first,
        );
        for (final (kind, step) in [('wheel', 53.0), ('fling', 611.0)]) {
          // The first frames are those of a cold start.
          for (final measured in [false, true]) {
            list.position.jumpTo(0);
            await tester.pump();
            final ui = <int>[];
            final raster = <int>[];
            for (var i = 0; i < (measured ? _frames : 60); i++) {
              final next = list.position.pixels + step;
              list.position.jumpTo(
                next > list.position.maxScrollExtent ? 0 : next,
              );
              final watch = Stopwatch()..start();
              await tester.pump(const Duration(milliseconds: 16));
              ui.add(watch.elapsedMicroseconds);
              if (i % 6 == 0) {
                await tester.runAsync(() async {
                  final watch = Stopwatch()..start();
                  final image = await boundary.toImage();
                  await image.toByteData();
                  raster.add(watch.elapsedMicroseconds);
                  image.dispose();
                });
              }
            }
            if (!measured) continue;
            debugPrint(
              'BENCH $name, $kind: build+layout+paint ${_stats(ui)}; '
              'raster ${_stats(raster)}',
            );
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await tester.pump(const Duration(seconds: 30));
        // As on a desktop with no screen reader.
      },
      semanticsEnabled: false,
      timeout: const Timeout(Duration(minutes: 8)),
    );
  }
}
