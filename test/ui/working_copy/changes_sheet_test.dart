import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' show exists, read, write;
import '../../_helpers/screenshot.dart' show loadAppFonts;

const _surface = Size(1280, 800);

Finder _line(String text) => find.text(text).first;

Future<ChangesWindow> _open(
  WidgetTester tester,
  RepoLocation repo, {
  Size surface = _surface,
  String first = 'TWO',
}) async {
  await tester.binding.setSurfaceSize(surface);
  final window = ChangesWindow.open(tester);
  await window.show(repo);
  await window.untilShown(find.text(first));
  return window;
}

Future<void> _settle(ChangesWindow window, RepoLocation repo) => window.until(
  () => window.container.read(stagingProvider(repo)).held == null,
  'git to catch up',
);

void main() {
  setUpAll(loadAppFonts);

  Future<RepoLocation> twoFiles(WidgetTester tester) async {
    final repo = await throwawayRepo(tester, {
      'a.txt': 'one\ntwo\nthree\n4\n5\n6\n7\n8\n9\nten\n',
      'b.txt': 'b\n',
    });
    write(
      repo.path,
      'a.txt',
      'one\nTWO\nplus\nthree\n4\n5\n6\n7\n8\n9\nTEN\n',
    );
    write(repo.path, 'b.txt', 'B\n');
    write(repo.path, 'fresh.txt', 'never seen\n');
    return repo;
  }

  testWidgets('a click takes a line and brings it back, fast ones too', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    expect(find.text('never seen'), findsOneWidget);
    await tester.tap(_line('plus'));
    await tester.tap(_line('two'));
    await tester.tap(_line('TWO'));
    await tester.tap(_line('two'));
    await tester.pump();
    await _settle(window, repo);
    expect(
      await window.git(repo, ['show', ':a.txt']),
      'one\ntwo\nTWO\nplus\nthree\n4\n5\n6\n7\n8\n9\nten\n',
    );
    expect(find.text('2 lines taken'), findsOneWidget);
    expect(window.failures, isEmpty);
    await window.close();
  });

  testWidgets('the keys move and take a line, a block and a file', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    // On the first file, then its lines: two, TWO, plus.
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.space);
    await _settle(window, repo);
    expect(
      await window.git(repo, ['show', ':a.txt']),
      'one\ntwo\nplus\nthree\n4\n5\n6\n7\n8\n9\nten\n',
    );
    await window.press(LogicalKeyboardKey.space, shift: true);
    await _settle(window, repo);
    expect(
      await window.git(repo, ['show', ':a.txt']),
      'one\nTWO\nplus\nthree\n4\n5\n6\n7\n8\n9\nten\n',
    );
    // Past the rest of the file, on the header of the next one.
    for (var i = 0; i < 3; i++) {
      await window.press(LogicalKeyboardKey.arrowDown);
    }
    await window.press(LogicalKeyboardKey.space);
    await _settle(window, repo);
    expect(await window.git(repo, ['show', ':b.txt']), 'B\n');
    expect(find.text('B'), findsWidgets);
    await window.close();
  });

  testWidgets('what git refuses goes back to the sheet, with the reason', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    final lock = File('${repo.path}/.git/index.lock')..createSync();
    await tester.tap(_line('plus'));
    await tester.pump();
    expect(window.container.read(stagingProvider(repo)).held, isNotNull);
    await _settle(window, repo);
    lock.deleteSync();
    expect(window.failures.first, contains('Could not take the line'));
    expect(find.text('1 line taken'), findsNothing);
    await window.close();
  });

  testWidgets('what another program stages is taken here too', (tester) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    await window.git(repo, ['add', 'a.txt']);
    await window.reload(repo);
    await window.untilShown(find.text('5 lines taken'));
    await window.close();
  });

  testWidgets('the sheet is where it was after another view', (tester) async {
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n', 'b.txt': 'b\n'});
    write(repo.path, 'a.txt', [for (var i = 0; i < 90; i++) 'a$i\n'].join());
    write(repo.path, 'b.txt', [for (var i = 0; i < 90; i++) 'b$i\n'].join());
    final window = await _open(tester, repo, first: 'a1');
    await tester.tap(find.byTooltip('Close a.txt'));
    await tester.pump();
    expect(find.text('a1'), findsNothing);
    await tester.drag(_line('b5'), const Offset(0, -600));
    await tester.pump(const Duration(seconds: 1));
    final at = tester.getTopLeft(_line('b40'));
    await window.show(null);
    await window.show(repo);
    await window.untilShown(find.text('b40'));
    expect(tester.getTopLeft(_line('b40')), at);
    expect(find.text('a1'), findsNothing);
    await window.close();
  });

  testWidgets('an edit that leaves the status as it was is shown', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    write(repo.path, 'b.txt', 'BE\n');
    await window.reload(repo);
    await window.untilShown(find.text('BE'));
    await window.close();
  });

  Future<void> choose(
    ChangesWindow window,
    Finder row,
    String item, {
    String? confirm,
  }) async {
    await window.tester.tap(row, buttons: kSecondaryButton);
    await window.untilShown(find.text(item));
    await window.tester.pump(const Duration(milliseconds: 400));
    await window.tester.tap(find.text(item));
    await window.tester.pump(const Duration(milliseconds: 400));
    if (confirm == null) return;
    await window.untilShown(find.text(confirm));
    await window.tester.pump(const Duration(milliseconds: 400));
    await window.tester.tap(find.text(confirm).last);
  }

  testWidgets('a line is discarded, another stashed', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    await tester.tap(_line('TWO'));
    await tester.pump();
    await choose(window, _line('plus'), 'Discard line', confirm: 'Discard');
    await window.until(() => find.text('plus').evaluate().isEmpty, 'discard');
    expect(
      read(repo.path, 'a.txt'),
      'one\nTWO\nthree\n4\n5\n6\n7\n8\n9\nTEN\n',
    );
    expect(find.text('1 line taken'), findsOneWidget);

    await choose(window, _line('Line 1'), 'Stash block');
    await window.until(() => find.text('B').evaluate().isEmpty, 'stash');
    expect(read(repo.path, 'b.txt'), 'b\n');
    expect(
      (await window.git(repo, ['stash', 'list'])).trim().split('\n'),
      hasLength(1),
    );
    expect(window.failures, isEmpty);
    await window.close();
  });

  testWidgets('a new file is deleted without the one beside it', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    write(repo.path, 'new/deep/one.txt', 'first\n');
    write(repo.path, 'new/deep/two.txt', 'second\n');
    final window = await _open(tester, repo);
    await choose(
      window,
      find.textContaining('new/deep/one.txt'),
      'Delete file',
      confirm: 'Delete',
    );
    await window.until(() => find.text('first').evaluate().isEmpty, 'delete');
    expect(exists(repo.path, 'new/deep/one.txt'), isFalse);
    expect(read(repo.path, 'new/deep/two.txt'), 'second\n');
    expect(find.text('second'), findsOneWidget);
    await window.close();
  });

  testWidgets('the filter leaves the files it finds, and takes only them', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    await tester.tap(find.byTooltip('Filter changed files'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField).first, 'b.t');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('TWO'), findsNothing);
    expect(find.text('B'), findsOneWidget);
    await tester.tap(find.text('Take shown'));
    await tester.pump();
    await _settle(window, repo);
    expect(
      await window.git(repo, ['diff', '--cached', '--name-only']),
      'b.txt\n',
    );
    await window.close();
  });

  testWidgets('a very long file is shown in full when asked', (tester) async {
    String lines(String end) =>
        [for (var i = 0; i < 10100; i++) '$i$end\n'].join();
    final repo = await throwawayRepo(tester, {'long.txt': lines('')});
    write(repo.path, 'long.txt', lines(' more'));
    final window = await _open(tester, repo, first: 'Load full diff');
    expect(find.text('0 more'), findsNothing);
    await tester.tap(find.text('Load full diff'));
    await tester.pump();
    await window.untilShown(find.textContaining('20200 lines changed'));
    expect(find.text('Load full diff'), findsNothing);
    await window.close();
  });

  testWidgets('changes that cannot be read say why, and can be tried again', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final index = File('${repo.path}/.git/index');
    final good = index.readAsBytesSync();
    index.writeAsStringSync('broken');
    final window = await _open(
      tester,
      repo,
      first: 'Failed to load the changes',
    );
    index.writeAsBytesSync(good);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await window.untilShown(find.text('TWO'));
    await window.close();
  });

  testWidgets('nothing overflows, at any width of the window', (tester) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    await tester.tap(_line('plus'));
    for (final textScale in [1.0, 1.3]) {
      await window.show(repo, textScale: textScale);
      for (var width = 640.0; width < 1100; width += 13.37) {
        await tester.binding.setSurfaceSize(Size(width, 640));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '$width at $textScale');
      }
    }
    await window.close();
  });

  testWidgets('a clean repository says so and can still amend', (tester) async {
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    final window = await _open(tester, repo, first: 'Working tree clean');
    await tester.tap(find.text('Amend'));
    await window.untilShown(find.textContaining('it keeps “Start”'));
    await tester.enterText(window.messageField, 'Begin');
    await tester.pump();
    window.container.read(triggerCommitProvider.notifier).state++;
    await window.until(() => window.message.isEmpty, 'the commit');
    expect(await window.git(repo, ['log', '--format=%s']), 'Begin\n');
    await window.close();
  });
}
