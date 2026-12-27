import 'dart:async';
import 'dart:io';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/diff_horizontal_scroll.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_strips.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/sheet_lines.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/git_sandbox.dart' show exists, read, write;
import '../../_helpers/hold_button.dart';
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

  testWidgets('a commit returns the arrow keys to the remaining lines', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    await tester.tap(_line('plus'));
    await tester.pump();
    await _settle(window, repo);
    await tester.enterText(window.messageField, 'Add a line');
    await window.press(LogicalKeyboardKey.enter, control: true);
    await window.until(() => window.message.isEmpty, 'the commit');
    await window.untilShown(find.text('Nothing taken yet'));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'changes');
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown), isTrue);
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

  /// A price that is another one now, with lines of another kind under it.
  Future<RepoLocation> menu(WidgetTester tester) async {
    final repo = await throwawayRepo(tester, {
      'menu.txt': 'Bread 3.20\nCake 2.00\nMilk\n',
    });
    write(repo.path, 'menu.txt', 'Bread 3.50\nCake 2.50\nMilk\nTea\n');
    return repo;
  }

  const half = 'Takes the new line and keeps the old one too';

  testWidgets('a click on either side of a replaced line takes both, and only '
      'that pair', (tester) async {
    final repo = await menu(tester);
    final window = await _open(tester, repo, first: 'Bread 3.50');
    Future<String> index() => window.git(repo, ['show', ':menu.txt']);

    await tester.tap(_line('Bread 3.50'));
    await _settle(window, repo);
    expect(await index(), 'Bread 3.50\nCake 2.00\nMilk\n');
    expect(find.text('2 lines taken'), findsOneWidget);
    expect(find.text(half), findsNothing);
    await tester.tap(_line('Bread 3.20'));
    await _settle(window, repo);
    expect(await index(), 'Bread 3.20\nCake 2.00\nMilk\n');

    // A line that is only new goes alone.
    await tester.tap(_line('Tea'));
    await _settle(window, repo);
    expect(await index(), 'Bread 3.20\nCake 2.00\nMilk\nTea\n');
    expect(window.failures, isEmpty);
    await window.close();
  });

  testWidgets('the keys take both sides, or one with Ctrl, which the box says '
      'in words', (tester) async {
    final repo = await menu(tester);
    final window = await _open(tester, repo, first: 'Bread 3.50');
    Future<String> index() => window.git(repo, ['show', ':menu.txt']);
    expect(
      find.textContaining('take one side of a replaced line'),
      findsOneWidget,
    );

    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.space);
    await _settle(window, repo);
    expect(await index(), 'Bread 3.50\nCake 2.00\nMilk\n');
    await window.press(LogicalKeyboardKey.space, control: true);
    await _settle(window, repo);
    expect(await index(), 'Bread 3.20\nBread 3.50\nCake 2.00\nMilk\n');
    expect(find.text(half), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_line('Cake 2.50'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(window, repo);
    expect(find.text('$half (2 lines)'), findsOneWidget);

    // A click makes a pair whole again.
    await tester.tap(_line('Bread 3.20'));
    await tester.tap(_line('Cake 2.00'));
    await _settle(window, repo);
    expect(await index(), 'Bread 3.50\nCake 2.50\nMilk\n');
    expect(find.textContaining('keeps the old one'), findsNothing);
    await window.close();
  });

  testWidgets('Refresh reads the files again, and so does opening the page', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    // The rest of the window keeps the status it read.
    final status = window.container.listen(
      repoStatusProvider(repo),
      (_, _) {},
    );
    write(repo.path, 'later.txt', 'made meanwhile\n');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('made meanwhile'), findsNothing);
    await tester.tap(find.byTooltip('Refresh (Ctrl+R)'));
    await window.untilShown(find.text('made meanwhile'));

    await window.show(null);
    write(repo.path, 'last.txt', 'made while away\n');
    await window.show(repo);
    await window.untilShown(find.text('made while away'));
    status.close();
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
    if (item == 'Delete file' || item == 'Ignore this folder') {
      await window.untilShown(find.text('More'));
      await window.tester.tap(find.text('More'));
    }
    await window.untilShown(find.text(item));
    await window.tester.pump(const Duration(milliseconds: 400));
    await window.tester.tap(find.text(item));
    await window.tester.pump(const Duration(milliseconds: 400));
    if (confirm == null) return;
    await window.untilShown(find.text(HoldButton.heldLabel(confirm)));
    await window.tester.pump(const Duration(milliseconds: 400));
    await holdToConfirm(window.tester, confirm);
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

  Future<void> discard(
    ChangesWindow window,
    RepoLocation repo,
    String line, {
    required String file,
    required String says,
    required String leaves,
    String item = 'Discard line',
  }) async {
    await choose(window, _line(line), item);
    await window.until(
      () =>
          find.text(HoldButton.heldLabel('Discard')).evaluate().isNotEmpty ||
          window.failures.isNotEmpty,
      'the question',
    );
    expect(window.failures, isEmpty);
    expect(find.textContaining('In "$file", $says. '), findsOneWidget);
    await holdToConfirm(window.tester, 'Discard');
    await window.until(
      () =>
          window.hasContents(repo, file, leaves) || window.failures.isNotEmpty,
      'the discard of $line',
    );
    expect(window.failures, isEmpty);
    expect(read(repo.path, file), leaves);
    await window.until(
      () => !window.container
          .read(shownFilesProvider(repo))
          .expand((file) => file.changes)
          .any((change) => change.line.content == line),
      'the sheet to be read again',
    );
  }

  testWidgets('discarding a replaced line brings the old one back to its '
      'place', (tester) async {
    final repo = await throwawayRepo(tester, {
      'a.txt': 'one\r\ntwo\r\nthree\r\nfour',
    });
    write(repo.path, 'a.txt', 'ONE\r\nTWO\r\nTHREE\r\nFOUR');
    final window = await _open(tester, repo, first: 'TWO\r');
    // The second of four in a row, from the side it has now.
    await discard(
      window,
      repo,
      'TWO\r',
      file: 'a.txt',
      says: '"TWO" goes away, and "two" comes back',
      leaves: 'ONE\r\ntwo\r\nTHREE\r\nFOUR',
    );
    // From the side it had, at the end of a file without a last new line.
    await discard(
      window,
      repo,
      'four',
      file: 'a.txt',
      says: '"FOUR" goes away, and "four" comes back',
      leaves: 'ONE\r\ntwo\r\nTHREE\r\nfour',
    );
    await window.close();
  });

  testWidgets('a discard keeps to its own line where some are taken, or where '
      'more were added than removed', (tester) async {
    final repo = await throwawayRepo(tester, {
      'a.txt': 'one\ntwo\nthree\n',
      'b.txt': 'b\n',
    });
    write(repo.path, 'a.txt', 'ONE\nTWO\nTHREE\n');
    write(repo.path, 'b.txt', 'B\nmore\n');
    final window = await _open(tester, repo);
    // Only the side that goes away is taken, so git counts two for three.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_line('one'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(window, repo);
    await discard(
      window,
      repo,
      'THREE',
      file: 'a.txt',
      says: '"THREE" goes away, and "three" comes back',
      leaves: 'ONE\nTWO\nthree\n',
    );
    await discard(
      window,
      repo,
      'more',
      file: 'b.txt',
      says: '"more" goes away',
      leaves: 'B\n',
    );
    await window.close();
  });

  testWidgets('chosen lines are discarded with the other side of each', (
    tester,
  ) async {
    final repo = await menu(tester);
    final window = await _open(tester, repo, first: 'Bread 3.50');
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.arrowDown);
    // From the new bread to the old cake: half of each.
    await window.press(LogicalKeyboardKey.arrowDown, shift: true);
    await discard(
      window,
      repo,
      'Cake 2.00',
      item: 'Discard 4 lines',
      file: 'menu.txt',
      says:
          '"Bread 3.50" and "Cake 2.50" go away, and '
          '"Bread 3.20" and "Cake 2.00" come back',
      leaves: 'Bread 3.20\nCake 2.00\nMilk\nTea\n',
    );
    await window.close();
  });

  testWidgets('one side of a replaced line is discarded with Ctrl', (
    tester,
  ) async {
    final repo = await menu(tester);
    final window = await _open(tester, repo, first: 'Bread 3.50');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_line('Cake 2.00'), buttons: kSecondaryButton);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await window.untilShown(find.text('Discard one side'));
    await tester.tap(find.text('Discard one side'));
    await window.untilShown(find.text(HoldButton.heldLabel('Discard')));
    expect(
      find.textContaining('In "menu.txt", "Cake 2.00" comes back. '),
      findsOneWidget,
    );
    await holdToConfirm(tester, 'Discard');
    const both = 'Bread 3.50\nCake 2.00\nCake 2.50\nMilk\nTea\n';
    await window.until(
      () => window.hasContents(repo, 'menu.txt', both),
      'the discard',
    );
    expect(read(repo.path, 'menu.txt'), both);

    // From the keys, on the new bread.
    await tester.tapAt(tester.getCenter(find.textContaining('menu.txt').first));
    await _settle(window, repo);
    await tester.tapAt(tester.getCenter(find.textContaining('menu.txt').first));
    await _settle(window, repo);
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.contextMenu, control: true);
    await window.untilShown(find.text('Discard one side'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));
    await window.press(LogicalKeyboardKey.contextMenu);
    await window.untilShown(find.text('Discard line'));
    await window.close();
  });

  testWidgets('a stashed line leaves its old side, and the others in place', (
    tester,
  ) async {
    final repo = await menu(tester);
    final window = await _open(tester, repo, first: 'Bread 3.50');
    await choose(window, _line('Bread 3.50'), 'Stash line');
    const left = 'Bread 3.20\nCake 2.50\nMilk\nTea\n';
    await window.until(
      () =>
          window.hasContents(repo, 'menu.txt', left) ||
          window.failures.isNotEmpty,
      'the stash',
    );
    expect(window.failures, isEmpty);
    expect(
      await window.git(repo, ['show', 'stash@{0}:menu.txt']),
      'Bread 3.50\nCake 2.00\nMilk\n',
    );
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

  testWidgets('a new file is ignored, which can be undone', (tester) async {
    final repo = await throwawayRepo(tester, {
      'a.txt': 'one\n',
      '.gitignore': '*.tmp\r\n',
    });
    // With it git writes the file again with other line ends.
    await tester.runAsync(
      () => sandbox.git(repo.path, ['config', 'core.autocrlf', 'input']),
    );
    write(repo.path, 'a.txt', 'TWO\n');
    write(repo.path, 'logs/run.log', 'new\n');
    final window = await _open(tester, repo);

    await tester.tap(
      find.textContaining('a.txt').first,
      buttons: kSecondaryButton,
    );
    await window.untilShown(find.text('Discard changes'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Ignore '), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));

    final row = find.textContaining('run.log').first;
    await tester.tap(row, buttons: kSecondaryButton);
    await window.untilShown(find.text('Ignore this file'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Ignore all *.log'), findsNothing);
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Ignore all *.log'), findsOneWidget);
    expect(find.text('Ignore this folder'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));

    await choose(window, row, 'Ignore this folder');
    await window.until(
      () => find.textContaining('run.log').evaluate().isEmpty,
      'the file to be ignored',
    );
    expect(read(repo.path, '.gitignore'), '*.tmp\r\n/logs/\r\n');
    final op = window.container.read(operationsProvider).first;
    expect(op.label, 'Add /logs/ to .gitignore');
    expect(op.point, isNotNull);

    final undone = await tester.runAsync(
      () =>
          window.container.read(restorePointsProvider).restore(repo, op.point!),
    );
    expect(undone, isA<GitSuccess<String>>());
    expect(read(repo.path, '.gitignore'), '*.tmp\r\n');
    expect(exists(repo.path, 'logs/run.log'), isTrue);
    await window.close();
  });

  testWidgets('without one, .gitignore is made and an undo removes it', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'a.txt': 'one\n'});
    write(repo.path, 'a.txt', 'TWO\n');
    write(repo.path, 'run.log', 'new\n');
    final window = await _open(tester, repo);
    await choose(
      window,
      find.textContaining('run.log').first,
      'Ignore this file',
    );
    await window.until(
      () => exists(repo.path, '.gitignore'),
      '.gitignore to be written',
    );
    await window.untilShown(find.textContaining('.gitignore'));
    expect(read(repo.path, '.gitignore'), '/run.log\n');
    final op = window.container.read(operationsProvider).first;
    await tester.runAsync(
      () =>
          window.container.read(restorePointsProvider).restore(repo, op.point!),
    );
    expect(exists(repo.path, '.gitignore'), isFalse);
    await window.close();
  });

  testWidgets('typing on lines names the filter and offers Clear', (
    tester,
  ) async {
    final window = await _open(tester, await twoFiles(tester));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ, character: 'q');
    await tester.pump();
    expect(find.textContaining('No file has'), findsOneWidget);
    expect(find.text('Filter'), findsOneWidget);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('TWO'), findsOneWidget);
    expect(find.text('Filter'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'changes');
    await window.close();
  });

  testWidgets('Escape clears filtering in the field and back on the lines', (
    tester,
  ) async {
    final window = await _open(tester, await twoFiles(tester));
    for (final leave in [false, true]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB, character: 'b');
      await tester.pumpAndSettle();
      expect(find.text('TWO'), findsNothing);
      if (leave) await window.press(LogicalKeyboardKey.arrowDown);
      await window.press(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('TWO'), findsOneWidget, reason: 'left field: $leave');
    }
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

  testWidgets('over 400 changes fold until opened, including on refresh', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'start': 'start\n'});
    write(repo.path, 'a.txt', 'first\n${'more\n' * 400}');
    write(repo.path, 'b.txt', 'second\n${'more\n' * 399}');
    final window = await _open(tester, repo, first: 'Show 401 lines');
    await window.untilShown(find.text('second'));
    expect(find.text('first'), findsNothing);
    expect(find.text('Take file'), findsNWidgets(2));
    await tester.tap(find.text('Show 401 lines'));
    await window.untilShown(find.text('first'));
    write(repo.path, 'a.txt', 'edited\n${'more\n' * 401}');
    await window.reload(repo);
    await window.untilShown(find.text('edited'));
    expect(find.text('Show 402 lines'), findsNothing);
    await window.close();
  });

  for (final action in ['Take file', 'Take all']) {
    testWidgets('$action includes all the lines of a folded file', (
      tester,
    ) async {
      final repo = await throwawayRepo(tester, {'start': 'start\n'});
      final lines = 'line\n' * 6000;
      write(repo.path, 'a.txt', lines);
      write(repo.path, 'b.txt', 'second\n');
      final window = await _open(tester, repo, first: 'Show 6,000 lines');
      await window.untilShown(find.text('second'));
      await tester.tap(find.text(action).first);
      await _settle(window, repo);
      expect(await window.git(repo, ['show', ':a.txt']), lines);
      expect(
        await window.git(repo, ['diff', '--cached', '--name-only']),
        action == 'Take all' ? 'a.txt\nb.txt\n' : 'a.txt\n',
      );
      await window.close();
    });
  }

  testWidgets('a very long file is shown in full when asked', (tester) async {
    String lines(String end) =>
        [for (var i = 0; i < 10100; i++) '$i$end\n'].join();
    final repo = await throwawayRepo(tester, {'long.txt': lines('')});
    write(repo.path, 'long.txt', lines(' more'));
    final window = await _open(tester, repo, first: 'Show 20,200 lines');
    expect(find.text('0 more'), findsNothing);
    await tester.tap(find.text('Show 20,200 lines'));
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
    final window = await _open(
      tester,
      repo,
      first: 'There are no changes to commit.',
    );
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Commit'), findsNothing);
    await window.untilShown(find.text('Start'));
    await tester.tap(find.text('Amend the last commit'));
    await window.untilShown(find.textContaining('it keeps “Start”'));
    await tester.enterText(window.messageField, 'Begin');
    await tester.pump();
    window.container.read(triggerCommitProvider.notifier).state++;
    await window.untilShown(find.text('Amend the last commit'));
    expect(await window.git(repo, ['log', '--format=%s']), 'Begin\n');
    await window.close();
  });

  testWidgets('lines chosen in two blocks go together, and are chosen no more '
      'after a discard', (tester) async {
    final repo = await twoFiles(tester);
    write(
      repo.path,
      'a.txt',
      'one\nTWO\nplus\nthree\n4\n5\n6\n7\n8\n9\nTEN\nmore\n',
    );
    final window = await _open(tester, repo, surface: const Size(700, 800));
    Future<void> choose(String line) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(_line(line));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await choose('plus');
    await choose('TEN');
    expect(window.container.read(stagingProvider(repo)).held, isNull);
    await tester.tap(_line('plus'));
    await _settle(window, repo);
    expect(
      await window.git(repo, ['show', ':a.txt']),
      'one\ntwo\nplus\nthree\n4\n5\n6\n7\n8\n9\nten\nTEN\n',
    );

    // Chosen, but another line is discarded: a click takes only its own.
    await choose('two');
    await choose('ten');
    await tester.tap(_line('B'), buttons: kSecondaryButton);
    await window.untilShown(find.text('Discard line'));
    await tester.tap(find.text('Discard line'));
    await window.untilShown(find.text(HoldButton.heldLabel('Discard')));
    await holdToConfirm(tester, 'Discard');
    await window.until(() => find.text('B').evaluate().isEmpty, 'discard');
    await tester.tap(_line('two'));
    await tester.pump();
    await _settle(window, repo);
    expect(
      await window.git(repo, ['show', ':a.txt']),
      'one\nplus\nthree\n4\n5\n6\n7\n8\n9\nten\nTEN\n',
    );
    expect(window.failures, isEmpty);
    await window.close();
  });

  for (final action in ['Discard', 'Stash']) {
    testWidgets(
      '$action refuses lines that changed meanwhile, and shows them',
      (
        tester,
      ) async {
        final repo = await twoFiles(tester);
        final window = await _open(tester, repo);
        await tester.tap(_line('plus'), buttons: kSecondaryButton);
        await window.untilShown(find.text('$action line'));
        write(repo.path, 'a.txt', 'one\nmine\nthree\n');
        await tester.tap(find.text('$action line'));
        await tester.pump();
        if (action == 'Discard') {
          final hold = find.text(HoldButton.heldLabel(action));
          await window.until(
            () => hold.evaluate().isNotEmpty || window.failures.isNotEmpty,
            'the question',
          );
          if (hold.evaluate().isNotEmpty) await holdToConfirm(tester, action);
        }
        await window.untilShown(find.text('mine'));
        expect(window.failures, hasLength(1));
        expect(read(repo.path, 'a.txt'), 'one\nmine\nthree\n');
        expect(await window.git(repo, ['stash', 'list']), isEmpty);
        await window.close();
      },
    );
  }

  /// What happens to a.txt between the menu of a line and what is chosen in
  /// it, seen by the sheet.
  Future<void> meanwhile(
    ChangesWindow window,
    RepoLocation repo,
    String now,
  ) async {
    switch (now) {
      case 'the line is another':
        write(repo.path, 'a.txt', 'one\nTWO\nmine\nthree\n');
      case 'the file is as it was':
        await window.git(repo, ['checkout', '-q', '--', 'a.txt']);
      case 'nothing is changed any more':
        await window.git(repo, ['checkout', '-q', '--', '.']);
        await window.git(repo, ['clean', '-q', '-f']);
      case 'the file is taken':
        await window.git(repo, ['add', 'a.txt']);
    }
    window.container.invalidate(gitReadOperationsProvider);
    await window.until(
      () => switch (now) {
        'the line is another' => find.text('mine').evaluate().isNotEmpty,
        'the file is as it was' => find.text('TEN').evaluate().isEmpty,
        'nothing is changed any more' =>
          find.text('There are no changes to commit.').evaluate().isNotEmpty,
        _ => find.text('5 lines taken').evaluate().isNotEmpty,
      },
      now,
    );
  }

  for (final (action, now) in [
    for (final action in ['Discard', 'Stash']) ...[
      (action, 'the line is another'),
      (action, 'the file is as it was'),
      (action, 'the file is taken'),
      (action, 'nothing is changed any more'),
    ],
    ('Take', 'the line is another'),
    ('Take', 'the file is as it was'),
    ('Take', 'nothing is changed any more'),
  ]) {
    testWidgets('$action does nothing and says so when $now', (tester) async {
      final repo = await twoFiles(tester);
      final window = await _open(tester, repo);
      await tester.tap(_line('plus'), buttons: kSecondaryButton);
      await window.untilShown(find.text('$action line'));
      await meanwhile(window, repo, now);
      Future<(String, String)> state() async => (
        read(repo.path, 'a.txt'),
        await window.git(repo, ['diff', '--cached']),
      );
      final before = await state();
      await tester.tap(find.text('$action line'));
      await window.until(() => window.failures.isNotEmpty, 'the reason');
      expect(
        window.failures.single,
        action == 'Take' && now != 'nothing is changed any more'
            ? 'Could not take the line: The file changed. Look at it again.'
            : '$action failed: '
                  'The diff changed. Review it again before applying.',
      );
      expect(find.text(HoldButton.heldLabel(action)), findsNothing);
      expect(await state(), before);
      expect(await window.git(repo, ['stash', 'list']), isEmpty);
      await window.close();
    });
  }

  testWidgets('lines that are not all there any more are left alone', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    for (final line in ['TWO', 'plus']) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(_line(line));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }
    await tester.tap(_line('plus'), buttons: kSecondaryButton);
    await window.untilShown(find.text('Stash 2 lines'));
    await meanwhile(window, repo, 'the line is another');
    await tester.tap(find.text('Stash 2 lines'));
    await window.until(() => window.failures.isNotEmpty, 'the reason');
    expect(read(repo.path, 'a.txt'), 'one\nTWO\nmine\nthree\n');
    expect(await window.git(repo, ['stash', 'list']), isEmpty);
    await window.close();
  });

  testWidgets('an error nobody expects is shown', (tester) async {
    final repo = await twoFiles(tester);
    await tester.binding.setSurfaceSize(_surface);
    final window = ChangesWindow.open(
      tester,
      overrides: [
        workingCopyPatchReaderProvider.overrideWithValue(
          (repo, path, {required staged}) => throw StateError('no patch today'),
        ),
      ],
    );
    await window.show(repo);
    await window.untilShown(find.text('TWO'));
    await tester.tap(_line('plus'), buttons: kSecondaryButton);
    await window.untilShown(find.text('Stash line'));
    await tester.tap(find.text('Stash line'));
    await window.until(() => window.failures.isNotEmpty, 'the reason');
    expect(window.failures.single, contains('no patch today'));
    await window.close();
  });

  testWidgets('a file clicked again while git catches up ends as asked last', (
    tester,
  ) async {
    final repo = await twoFiles(tester);
    Completer<void>? refresh;
    var loads = 0;
    final window = ChangesWindow.open(
      tester,
      overrides: [
        repoStatusProvider(repo).overrideWith((ref) async {
          loads++;
          await refresh?.future;
          return ref.read(gitReadOperationsProvider).getStatus(repo);
        }),
      ],
    );
    await tester.binding.setSurfaceSize(_surface);
    await window.show(repo);
    await window.untilShown(find.text('TWO'));
    refresh = Completer();
    final header = find.textContaining('b.txt').first;
    final before = loads;
    await tester.tap(header);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('2 lines taken'), findsOneWidget);
    await window.until(() => loads > before, 'the refresh');
    // Already so on screen, although git was not read again.
    expect(window.container.read(stagingProvider(repo)).held, isNotNull);
    expect(await window.git(repo, ['show', ':b.txt']), 'B\n');
    await tester.tap(header);
    await tester.tap(header);
    await tester.tap(header);
    await tester.pump();
    expect(find.text('2 lines taken'), findsNothing);
    refresh.complete();
    refresh = null;
    await _settle(window, repo);
    expect(await window.git(repo, ['show', ':b.txt']), 'b\n');
    expect(window.failures, isEmpty);
    await window.close();
  });

  testWidgets('Take folder respects the file filter', (tester) async {
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    write(repo.path, 'lib/one.txt', 'first\n');
    write(repo.path, 'lib/two.txt', 'second\n');
    final window = await _open(tester, repo, first: 'second');
    await tester.runAsync(
      () => window.container
          .read(appSettingsProvider.notifier)
          .setFileListsAsTree(true),
    );
    await tester.tap(find.byTooltip('Filter changed files'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'two.txt');
    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    await tester.tap(find.byType(SheetFolder), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take folder'));
    await tester.pumpAndSettle();
    await _settle(window, repo);
    expect(
      await window.git(repo, ['diff', '--cached', '--name-only']),
      'lib/two.txt\n',
    );
    await window.close();
  });

  testWidgets('as a tree, folders with one child are one, and close', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    write(repo.path, 'lib/ui/deep/one.txt', 'first\n');
    write(repo.path, 'lib/ui/deep/two.txt', 'second\n');
    final window = ChangesWindow.open(tester);
    await tester.runAsync(() async {
      final settings = window.container.read(appSettingsProvider.notifier);
      await settings.loaded;
      await settings.setFileListsAsTree(true);
    });
    await tester.binding.setSurfaceSize(_surface);
    await window.show(repo);
    await window.untilShown(find.text('second'));
    expect(find.text('lib/ui/deep'), findsOneWidget);
    await tester.tap(find.text('lib/ui/deep'));
    await tester.pump();
    expect(find.text('second'), findsNothing);
    expect(find.text('two.txt'), findsNothing);
    await tester.tap(find.text('lib/ui/deep'));
    await tester.pump();
    expect(find.text('second'), findsOneWidget);
    final folder = find.byType(SheetFolder);
    await tester.tap(folder, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Ignore this folder'), findsOneWidget);
    expect(tester.widget<SheetFolder>(folder).current, isTrue);
    await tester.tap(find.text('Ignore this folder'));
    await window.untilShown(find.textContaining('.gitignore'));
    expect(read(repo.path, '.gitignore').trim(), '/lib/ui/deep/');
    await window.close();
  });

  testWidgets('a reader hears what a file and a line are, and takes them', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final repo = await twoFiles(tester);
    final window = await _open(tester, repo);
    SemanticsNode node(String label) =>
        tester.getSemantics(find.bySemanticsLabel(RegExp(label)).first);
    final file = node(r'^b\.txt, modified');
    expect(file.flagsCollection.isButton, isTrue);
    expect(file.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.binding.performSemanticsAction(
      SemanticsActionEvent(
        type: SemanticsAction.tap,
        viewId: tester.view.viewId,
        nodeId: file.id,
      ),
    );
    await tester.pump();
    await _settle(window, repo);
    expect(await window.git(repo, ['show', ':b.txt']), 'B\n');
    final line = find.semantics.byLabel(RegExp('plus'));
    tester.semantics.tap(line);
    await tester.pump();
    await _settle(window, repo);
    expect(await window.git(repo, ['show', ':a.txt']), contains('plus'));
    await window.close();
    semantics.dispose();
  });

  testWidgets('side by side, the halves are the same everywhere and a long '
      'line scrolls in its own', (tester) async {
    final repo = await throwawayRepo(tester, {
      'a.txt': 'short\n',
      'b.txt': '${'long ' * 80}\n',
      'c.txt': 'gone\n',
    });
    write(repo.path, 'a.txt', 'brief\n');
    write(repo.path, 'b.txt', 'cut\n');
    write(repo.path, 'c.txt', 'gone\n${'wide ' * 80}\n');
    final window = ChangesWindow.open(tester);
    window.container.read(diffViewModeProvider.notifier).state =
        DiffViewMode.sideBySide;
    await tester.binding.setSurfaceSize(_surface);
    await window.show(repo);
    await window.untilShown(find.text('cut'));

    final halves = find.byType(SheetLines).evaluate().length;
    expect(halves, 6);
    final lefts = [
      for (var i = 0; i < halves; i++)
        tester.getTopLeft(find.byType(SheetLines).at(i)).dx,
    ];
    expect(lefts.toSet(), hasLength(2), reason: '$lefts');
    final sheet = tester.getRect(find.byType(DiffStrips).first);
    expect(lefts.toSet().first, sheet.left);
    final middle = lefts.toSet().last;
    expect(middle - sheet.left, (sheet.width - 1) / 2 + 1);

    final right = tester.getTopLeft(find.text('cut'));
    final long = find.textContaining('long long');
    final left = tester.getTopLeft(long);
    await tester.drag(
      find.ancestor(of: long, matching: find.byType(DiffHorizontalScroll)),
      const Offset(-300, 0),
      kind: PointerDeviceKind.trackpad,
      warnIfMissed: false,
    );
    await tester.pump();
    expect(tester.getTopLeft(long).dx, lessThan(left.dx));
    expect(tester.getTopLeft(find.text('cut')), right);
    await window.close();
  });
}
