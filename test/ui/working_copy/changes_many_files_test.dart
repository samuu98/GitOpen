import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' show write;
import '../../_helpers/screenshot.dart' show loadAppFonts;

const _count = 200;

String _name(int i) => 'f${'$i'.padLeft(3, '0')}.txt';

/// Reads of lines that wait until they are let through.
class _Gate {
  Completer<void>? shut = Completer<void>();
  final List<String> asked = [];
  final List<String> stopped = [];

  void open() {
    shut?.complete();
    shut = null;
  }
}

Finder _header(String path) => find.byWidgetPredicate(
  (widget) => widget is SheetFileHeader && widget.file.path == path,
);

void main() {
  setUpAll(loadAppFonts);

  Future<(ChangesWindow, RepoLocation, _Gate)> show(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final repo = await throwawayRepo(tester, {
      for (var i = 0; i < _count; i++) _name(i): 'old $i\n',
    });
    for (var i = 0; i < _count; i++) {
      write(repo.path, _name(i), 'line $i\nand $i\nmore $i\n');
    }
    final gate = _Gate();
    final window = ChangesWindow.open(
      tester,
      overrides: [
        fileDiffsReaderProvider.overrideWith((ref) {
          final git = GitCliFileReader(ref.watch(gitProcessRunnerProvider));
          return (repo, {required paths, required staged, cancel}) async {
            gate.asked.addAll(paths);
            unawaited(cancel?.then((_) => gate.stopped.addAll(paths)));
            await gate.shut?.future;
            return git.getFileDiffs(
              repo,
              staged: staged,
              paths: paths,
              cancel: cancel,
            );
          };
        }),
      ],
    );
    await window.show(repo);
    await window.untilShown(find.byType(SheetFileHeader));
    return (window, repo, gate);
  }

  ScrollPosition scroll(WidgetTester tester) => Scrollable.of(
    tester.element(find.byType(SheetFileHeader).first),
  ).position;

  Future<void> settle(ChangesWindow window, RepoLocation repo) => window.until(
    () => window.container.read(stagingProvider(repo)).held == null,
    'git to catch up',
  );

  testWidgets('files are there, and taken, before their lines are read', (
    tester,
  ) async {
    final (window, repo, gate) = await show(tester);
    expect(find.text('$_count files changed'), findsOneWidget);
    expect(find.text('line 0'), findsNothing);

    // The keys, on the first file and on the last one.
    await window.press(LogicalKeyboardKey.space);
    await window.press(LogicalKeyboardKey.end);
    await tester.pump();
    expect(_header(_name(_count - 1)), findsOneWidget);
    await window.press(LogicalKeyboardKey.space);
    final staging = window.container.read(stagingProvider(repo));
    expect(staging.held, isNotNull);
    expect(
      staging.held!.where((f) => staging.takes(f) ?? false).map((f) => f.path),
      [_name(0), _name(_count - 1)],
    );
    await settle(window, repo);
    Future<List<String>> index() async => (await window.git(repo, [
      'diff',
      '--cached',
      '--name-only',
    ])).trim().split('\n');
    expect(await index(), [_name(0), _name(_count - 1)]);

    await tester.tap(find.byTooltip('Filter changed files'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField).first, 'f05');
    await tester.pump(const Duration(milliseconds: 400));
    expect(_header(_name(50)), findsOneWidget);
    expect(_header(_name(0)), findsNothing);
    await tester.tap(find.text('Take shown'));
    await tester.pump();
    await settle(window, repo);
    expect(await index(), hasLength(12));
    expect(window.failures, isEmpty);

    gate.open();
    await window.untilShown(find.text('line 50'));
    await window.close();
  });

  testWidgets('only lines near the screen are read, and those left behind are '
      'forgotten', (tester) async {
    final (window, _, gate) = await show(tester);
    await window.until(() => gate.asked.isNotEmpty, 'the first read');
    final first = gate.asked.toList();
    expect(first.first, _name(0));
    expect(first.length, lessThanOrEqualTo(32));

    scroll(tester).jumpTo(scroll(tester).maxScrollExtent);
    await window.until(
      () => gate.asked.contains(_name(_count - 1)),
      'the read of the end',
    );
    expect(gate.stopped, unorderedEquals(first));
    // Those on screen come first.
    final shown = tester
        .widgetList<SheetFileHeader>(find.byType(SheetFileHeader))
        .map((header) => header.file.path);
    expect(shown, contains(gate.asked[first.length]));

    gate.open();
    await window.untilShown(find.text('line ${_count - 1}'));
    expect(gate.asked, isNot(contains(_name(_count ~/ 2))));
    expect(find.byType(SheetFileHeader).evaluate().length, lessThan(20));
    await window.close();
  });

  testWidgets('scrolling up over files that load does not move the page', (
    tester,
  ) async {
    final (window, repo, gate) = await show(tester);
    // Folded in by the first guess of their heights, with other real ones.
    for (var i = 0; i < _count; i++) {
      write(repo.path, _name(i), 'line $i\n${'more\n' * (i % 9 * 5)}');
    }
    await window.reload(repo);
    scroll(tester).jumpTo(scroll(tester).maxScrollExtent / 2);
    await tester.pump();
    gate.open();
    await window.untilShown(find.textContaining('line '));
    for (var i = 0; i < 4; i++) {
      gate.shut = Completer();
      final position = scroll(tester);
      position.jumpTo(position.pixels - 3500);
      await tester.pump();
      final here = tester
          .widgetList<SheetFileHeader>(find.byType(SheetFileHeader))
          .toList();
      // The first whose name is on the screen.
      final edge = tester.getTopLeft(find.byType(SingleChildScrollView).first);
      double topOf(String path) => tester.getTopLeft(_header(path)).dy;
      final header = here
          .map((header) => header.file.path)
          .firstWhere((path) => topOf(path) >= edge.dy);
      double top() => topOf(header);
      final before = top();
      gate.open();
      final above = here.first.file.path;
      await window.until(
        () => window.container
            .read(changesProvider(repo))
            .value!
            .any((file) => file.path == above && file.isRead),
        'the lines above',
      );
      expect(top(), moreOrLessEquals(before, epsilon: .5), reason: 'step $i');
    }
    await window.close();
  });

  testWidgets('another view and back leaves the page where it was', (
    tester,
  ) async {
    final (window, repo, gate) = await show(tester);
    gate.open();
    scroll(tester).jumpTo(scroll(tester).maxScrollExtent / 2);
    await tester.pump();
    await window.untilShown(find.textContaining('line '));
    await window.until(() => find.text('more 99').evaluate().isNotEmpty);
    final at = tester.getTopLeft(find.text('more 99').first);
    await window.show(null);
    gate.shut = Completer();
    await window.show(repo);
    await window.untilShown(find.byType(SheetFileHeader));
    gate.open();
    await window.untilShown(find.text('more 99'));
    expect(tester.getTopLeft(find.text('more 99').first), at);
    await window.close();
  });
}
