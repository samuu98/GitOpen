// Frame times of the conflict view with large files, in debug mode:
//
//   flutter test test/ui/conflicts/conflict_benchmark.dart --concurrency=1
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_file_view.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/result_editor.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/screenshot.dart';

class _Read implements GitReadOperations {
  _Read(String text) : bytes = utf8.encode(text);
  final Uint8List bytes;

  @override
  Future<Uint8List?> readWorkingFile(RepoLocation repo, String path) async =>
      bytes;

  @override
  Future<int> conflictMarkerSize(RepoLocation repo, String path) async => 7;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

String _line(int i) =>
    '  const reading$i = station.readings.at(-$i) ?? fallback($i);\n';

String _file({required int lines, required int conflicts}) {
  final text = StringBuffer();
  for (var i = 0; i < lines; i++) {
    if (i % (lines ~/ conflicts) == 0) {
      text
        ..write('<<<<<<< HEAD\n')
        ..write(_line(i))
        ..write(_line(i + 1))
        ..write('=======\n')
        ..write(_line(i + 2))
        ..write('>>>>>>> topic\n');
    }
    text.write(_line(i));
  }
  return '$text';
}

String _stats(List<int> micros) {
  final sorted = [...micros]..sort();
  double at(double q) => sorted[(sorted.length * q).floor()] / 1000;
  return 'p50 ${at(0.5).toStringAsFixed(2)} ms, '
      'p95 ${at(0.95).toStringAsFixed(2)} ms, '
      'max ${(sorted.last / 1000).toStringAsFixed(2)} ms';
}

void main() {
  for (final (name, lines, conflicts) in [
    ('a small file', 60, 2),
    ('200 conflicts', 4000, 200),
    ('20,000 lines', 20000, 2),
  ]) {
    testWidgets(name, (tester) async {
      await loadAppFonts();
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            conflictDraftsProvider.overrideWithValue(ConflictDrafts()),
            gitReadOperationsProvider.overrideWithValue(
              _Read(_file(lines: lines, conflicts: conflicts)),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.light()]),
            home: Scaffold(
              body: ConflictFileView(
                repo: const RepoLocation(RepoId('r'), '/r', 'r'),
                entry: const WorkingFileEntry(
                  path: 'src/station.ts',
                  indexState: WorkingFileState.unmodified,
                  workingTreeState: WorkingFileState.conflicted,
                ),
                ours: const SideLook(ConflictSide('main'), lane: 1),
                theirs: const SideLook(ConflictSide('topic'), lane: 0),
                onResolved: () async {},
                onOpenExternal: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> measure(
        String what,
        int times,
        Future<void> Function(int i) act,
      ) async {
        final frames = <int>[];
        for (var i = 0; i < times; i++) {
          await act(i);
          final watch = Stopwatch()..start();
          await tester.pump(const Duration(milliseconds: 16));
          frames.add(watch.elapsedMicroseconds);
        }
        debugPrint('BENCH $name, $what: ${_stats(frames)}');
      }

      final list = tester
          .stateList<ScrollableState>(
            find.descendant(
              of: find.byType(ResultEditor),
              matching: find.byType(Scrollable),
            ),
          )
          .firstWhere((state) => state.position.axis == Axis.vertical);
      // The first frames compile the code, which a release build does not do.
      for (var i = 0; i < 300; i++) {
        list.position.jumpTo(list.position.pixels + 611);
        await tester.pump(const Duration(milliseconds: 16));
      }
      for (final (what, step) in [('wheel', 53.0), ('fling', 611.0)]) {
        list.position.jumpTo(0);
        await tester.pump();
        await measure(
          what,
          300,
          (_) async => list.position.jumpTo(list.position.pixels + step),
        );
      }
      final keep = find.descendant(
        of: find.byType(ConflictSideCard).first,
        matching: find.byType(AppButton),
      );
      await measure('keep a side', 60, (_) => tester.tap(keep));
      await measure(
        'next conflict',
        60,
        (_) => tester.tap(find.byTooltip('Following conflict (Alt+Down)')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final before = tester.widget<TextField>(field).controller!.text;
      await measure(
        'typing',
        100,
        (i) async => tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: '${'x' * (i + 1)}$before',
            selection: TextSelection.collapsed(offset: i + 1),
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
