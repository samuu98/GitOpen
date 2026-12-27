import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/command_palette/command_palette.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';
import 'package:gitopen/ui/working_copy/taken_lines.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/screenshot.dart' show loadAppFonts;

const _nine = '1\n2\n3\n4\n5\n6\n7\n8\n9\n';

void main() {
  setUpAll(loadAppFonts);

  Future<ChangesWindow> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    return ChangesWindow.open(tester);
  }

  Finder stop(String summary) => find.byWidgetPredicate(
    (widget) => widget is ChainStop && widget.commit.summary == summary,
  );
  final card = find.byType(PreviewCard);
  Finder inCard(String words) =>
      find.descendant(of: card, matching: find.textContaining(words));

  /// Three commits that nobody has yet, with a staged and an unstaged line.
  Future<RepoLocation> start(WidgetTester tester, ChangesWindow window) async {
    final repo = await throwawayRepo(tester, {'a.txt': _nine});
    await tester.runAsync(() async {
      await sandbox.commit(repo.path, {'b.txt': 'b\n'}, 'Draw the rose');
      await sandbox.commit(repo.path, {'c.txt': 'c\n'}, 'Group samples');
      sandbox.write(repo.path, 'a.txt', _nine.replaceFirst('2', 'two'));
      await sandbox.git(repo.path, ['add', 'a.txt']);
      sandbox.write(
        repo.path,
        'a.txt',
        _nine.replaceFirst('2', 'two').replaceFirst('9', 'nine'),
      );
    });
    await window.show(repo);
    await window.untilShown(find.text('2 lines taken'));
    await window.untilShown(stop('Draw the rose'));
    return repo;
  }

  Future<TestGesture> lift(WidgetTester tester, Finder over) async {
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(TakenLines)) + const Offset(60, 20),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(over));
    await tester.pump(const Duration(milliseconds: 300));
    return gesture;
  }

  testWidgets('what is taken goes into the commit it is dropped on', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    final place = tester.getRect(stop('Draw the rose'));

    final drag = await lift(tester, stop('Draw the rose'));

    final lit = stop('Draw the rose');
    expect(find.descendant(of: lit, matching: find.text('Add to')), findsOne);
    expect(tester.getRect(lit), place, reason: 'nothing moves');
    expect(
      find.descendant(
        of: stop('Group samples'),
        matching: find.text('Add to'),
      ),
      findsNothing,
    );
    await drag.up();
    await window.untilShown(inCard('No conflicts expected'));
    expect(inCard('Add to “Draw the rose”'), findsOneWidget);
    expect(inCard('Rewrites 2 commits'), findsOneWidget);
    expect(inCard('Group samples'), findsOneWidget);
    expect(find.text('Add to'), findsNothing);

    await tester.tap(find.widgetWithText(AppButton, 'Add'));
    await window.untilShown(find.text('Nothing taken yet'));

    expect(window.failures, isEmpty);
    expect(card, findsNothing);
    expect(
      await window.git(repo, ['log', '--format=%s']),
      startsWith('Group samples\nDraw the rose\n'),
    );
    expect(
      await window.git(repo, ['show', 'HEAD^:a.txt']),
      _nine.replaceFirst('2', 'two'),
    );
    expect(
      File('${repo.path}/a.txt').readAsStringSync(),
      _nine.replaceFirst('2', 'two').replaceFirst('9', 'nine'),
    );
    await window.close();
  });

  testWidgets('Enter confirms the ready Add card', (tester) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    await tester.tap(stop('Group samples'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add what is taken to this commit…'));
    await window.untilShown(inCard('No conflicts expected'));
    await window.press(LogicalKeyboardKey.enter);
    await window.untilShown(find.text('Nothing taken yet'));
    expect(card, findsNothing);
    expect(
      await window.git(repo, ['show', 'HEAD:a.txt']),
      _nine.replaceFirst('2', 'two'),
    );
    await window.close();
  });

  testWidgets('Enter on Cancel leaves the taken lines alone', (tester) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    await tester.tap(stop('Group samples'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add what is taken to this commit…'));
    await window.untilShown(inCard('No conflicts expected'));
    final cancel = Focus.of(tester.element(inCard('Cancel')))..requestFocus();
    await tester.pump();
    expect(cancel.hasPrimaryFocus, isTrue);
    await window.press(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(find.text('2 lines taken'), findsOneWidget);
    expect(await window.git(repo, ['show', 'HEAD:a.txt']), _nine);
    await window.close();
  });

  testWidgets('Escape lets go of the lines', (tester) async {
    final window = await open(tester);
    await start(tester, window);

    final drag = await lift(tester, stop('Draw the rose'));
    await window.press(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Add to'), findsNothing);
    await drag.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(card, findsNothing);
    await window.close();
  });

  testWidgets('the keys do the same, from the menu of the commit', (
    tester,
  ) async {
    final window = await open(tester);
    await start(tester, window);

    final ink = find.descendant(
      of: stop('Group samples'),
      matching: find.byType(InkWell),
    );
    Focus.of(
      tester.element(find.descendant(of: ink, matching: find.byType(Stack))),
    ).requestFocus();
    await tester.pump();
    await window.press(LogicalKeyboardKey.f10, shift: true);
    await tester.pumpAndSettle();
    expect(find.text('Show in History'), findsOneWidget);
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.enter);
    await window.untilShown(inCard('Add to “Group samples”'));

    await window.press(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    await window.close();
  });

  testWidgets('the command palette adds to a commit, when something is taken', (
    tester,
  ) async {
    final window = await open(tester);
    final path = (await start(tester, window)).path;
    final repo = (await tester.runAsync(
      () => window.container.read(workspaceManagerProvider.notifier).open(path),
    ))!.location;
    await window.show(repo);
    await window.untilShown(find.text('2 lines taken'));
    await window.untilShown(stop('Group samples'));
    final chain = tester.element(find.byType(CommitChain));
    final commands = find.textContaining('Add what is taken to “');

    final chosen = CommandPalette.show(chain);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'add what');
    await tester.pumpAndSettle();
    expect(commands, findsNWidgets(3));
    await tester.tap(find.textContaining('Add what is taken to “Group'));
    await tester.pumpAndSettle();
    await (await chosen)!.run(chain, chain as WidgetRef);
    await window.untilShown(inCard('Add to “Group samples”'));

    await window.git(repo, ['restore', '--staged', '.']);
    await window.reload(repo);
    await window.untilShown(find.text('Nothing taken yet'));
    unawaited(CommandPalette.show(chain));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'add what');
    await tester.pumpAndSettle();
    expect(commands, findsNothing);
    await window.close();
  });

  testWidgets('with nothing taken, there is nothing to add or to drag', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': _nine});
    await window.show(repo);
    await window.untilShown(find.byType(ChainStop));

    await tester.tap(find.byType(ChainStop), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    final entry = find.text(
      'Add to this commit (nothing is taken yet)',
    );
    expect(entry, findsOneWidget);
    await tester.tap(entry, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    await window.close();
  });

  testWidgets('a conflict names the file and the commit, and can be left', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': _nine});
    await tester.runAsync(() async {
      await sandbox.commit(repo.path, {
        'a.txt': _nine.replaceFirst('5', 'five'),
      }, 'Count by five');
      await sandbox.commit(repo.path, {
        'a.txt': _nine.replaceFirst('5', 'V'),
      }, 'Use Roman numbers');
      sandbox.write(repo.path, 'a.txt', _nine.replaceFirst('5', 'fünf'));
      await sandbox.git(repo.path, ['add', 'a.txt']);
    });
    await window.show(repo);
    await window.untilShown(find.text('2 lines taken'));
    await window.untilShown(stop('Count by five'));
    final before = await tester.runAsync(() => sandbox.stateOf(repo.path));

    final drag = await lift(tester, stop('Count by five'));
    await drag.up();
    await window.untilShown(inCard('1 conflict expected in a.txt'));
    expect(inCard('At “Count by five”'), findsOneWidget);
    expect(
      tester.widget<AppButton>(find.widgetWithText(AppButton, 'Add')).onPressed,
      isNotNull,
      reason: 'it can go on',
    );

    await tester.tap(find.widgetWithText(AppButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(await tester.runAsync(() => sandbox.stateOf(repo.path)), before);
    await window.close();
  });

  testWidgets('the older commits take them too, and so does a repository on '
      'no branch', (tester) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    await window.git(repo, ['checkout', '-q', '--detach']);
    await window.reload(repo);
    await window.untilShown(find.textContaining('No branch is checked out'));
    await window.untilShown(find.text('+1 more'));

    final drag = await lift(tester, find.text('+1 more'));
    await drag.up();
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('  Start'));
    await window.untilShown(inCard('No conflicts expected'));
    expect(inCard('Add to “Start”'), findsOneWidget);
    expect(inCard('Rewrites 3 commits'), findsOneWidget);
    expect(inCard('No branch is checked out'), findsOneWidget);

    await tester.tap(find.widgetWithText(AppButton, 'Add'));
    await window.untilShown(find.text('Nothing taken yet'));
    expect(window.failures, isEmpty);
    expect(
      await window.git(repo, ['show', 'HEAD~2:a.txt']),
      _nine.replaceFirst('2', 'two'),
    );
    await window.close();
  });

  testWidgets('a click opens the list of the older commits, and each has the '
      'same menu', (tester) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    await window.git(repo, ['checkout', '-q', '--detach']);
    await window.reload(repo);
    await window.untilShown(find.text('+1 more'));

    await tester.tap(find.text('+1 more'));
    await tester.pumpAndSettle();
    await window.press(LogicalKeyboardKey.arrowDown);
    await window.press(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Show in History'), findsOneWidget);
    await tester.tap(find.text('Add what is taken to this commit…'));
    await window.untilShown(inCard('Add to “Start”'));
    await window.close();
  });

  testWidgets('with files in conflict nothing is added, and no card waits', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    final chain = tester.element(find.byType(CommitChain)) as WidgetRef;
    final commit = tester.widget<ChainStop>(stop('Draw the rose')).commit;
    await tester.runAsync(() async {
      await sandbox.git(repo.path, ['commit', '-qam', 'Count in words']);
      await sandbox.git(repo.path, ['checkout', '-q', '-b', 'side', 'HEAD^']);
      await sandbox.commit(repo.path, {
        'a.txt': _nine.replaceFirst('2', 'zwei'),
      }, 'Count in German');
      await sandbox.git(repo.path, ['merge', 'main']).catchError((_) => '');
    });
    await window.reload(repo);
    await window.until(
      () =>
          window.container.read(repoStatusProvider(repo)).value?.hasConflicts ??
          false,
      'the conflict',
    );
    await askToAdd(chain, repo, commit);
    await tester.pump();
    expect(window.failures.first, 'Solve the files in conflict first.');
    expect(window.container.read(openAdditionProvider(repo.id)), isNull);
    await window.close();
  });

  testWidgets('fits a narrow window with large text', (tester) async {
    final window = await open(tester);
    final repo = await start(tester, window);
    await tester.binding.setSurfaceSize(const Size(720, 520));
    await window.show(repo, palette: AppPalette.dark(), textScale: 1.3);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(ChainStop).first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add what is taken to this commit…'));
    await window.untilShown(inCard('No conflicts expected'));

    expect(tester.takeException(), isNull);
    final bounds = Offset.zero & const Size(720, 520);
    expect(bounds.contains(tester.getTopLeft(card)), isTrue);
    expect(bounds.contains(tester.getBottomRight(card)), isTrue);
    await window.close();
  });
}
