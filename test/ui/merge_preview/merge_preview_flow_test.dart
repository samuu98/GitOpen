import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/screenshot.dart';

/// The whole window over a throwaway repository, with the real git.
void main() {
  late PreviewRepo repo;
  late AppWindow app;

  setUpAll(loadAppFonts);

  Finder sign(String name) => find.byWidgetPredicate(
    (w) =>
        w is RefSign && w.decoration.name == name && !w.decoration.isForecast,
  );
  Finder forecast(String name) => find.byWidgetPredicate(
    (w) => w is RefSign && w.decoration.name == name && w.decoration.isForecast,
  );
  final card = find.byType(PreviewCard);
  Finder inCard(String text) =>
      find.descendant(of: card, matching: find.textContaining(text));
  Finder confirm(String verb) => find.descendant(
    of: card,
    matching: find.widgetWithText(AppButton, verb),
  );

  Future<void> open(
    WidgetTester tester, {
    bool clash = true,
    Size size = const Size(1440, 900),
  }) async {
    repo = PreviewRepo.create(clash: clash);
    addTearDown(repo.delete);
    app = await AppWindow.open(
      tester,
      size: size,
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.waitFor(sign(PreviewRepo.wind));
  }

  Future<TestGesture> lift(WidgetTester tester, Offset from) async {
    final mouse = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveBy(const Offset(6, 6));
    await tester.pump(const Duration(milliseconds: 20));
    return mouse;
  }

  Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
    final mouse = await lift(tester, from);
    await mouse.moveTo(to);
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 20));
  }

  Future<void> join(WidgetTester tester) async {
    await drag(
      tester,
      tester.getCenter(sign(PreviewRepo.wind)),
      tester.getCenter(sign('main').first),
    );
    await app.waitFor(inCard('No conflicts expected'));
  }

  testWidgets('a drop draws the future and changes nothing', (tester) async {
    await open(tester);
    final before = repo.state;
    await join(tester);
    expect(inCard('Merge into main'), findsOneWidget);
    expect(inCard('Adds 1 commit, keeps the 3 you made'), findsOneWidget);
    expect(inCard('git merge'), findsOneWidget);
    expect(inCard('Nothing has moved yet'), findsOneWidget);
    expect(find.text('preview'), findsOneWidget);
    expect(find.text('Merge feature/wind-rose'), findsOneWidget);
    expect(forecast('main'), findsOneWidget);
    // The one that is there stays there, and so does the current commit.
    expect(sign('main'), findsWidgets);
    expect(
      tester.widget<GraphMap>(find.byType(GraphMap)).headSha!.value,
      repo.sha('HEAD'),
    );

    await app.tap(find.descendant(of: card, matching: find.text('Rebase')));
    await app.waitFor(inCard('1 conflict expected in src/units.ts'));
    expect(inCard('Move on top of main'), findsOneWidget);
    expect(inCard('Rewrites 3 commits, none pushed yet'), findsOneWidget);
    expect(inCard('At “${PreviewRepo.first}”'), findsOneWidget);
    expect(inCard('Switches to feature/wind-rose first'), findsOneWidget);
    expect(find.text('preview'), findsNWidgets(3));
    expect(inCard('Nothing has moved yet'), findsOneWidget);
    expect(forecast('main'), findsNothing);
    expect(forecast(PreviewRepo.wind), findsOneWidget);
    expect(sign(PreviewRepo.wind), findsOneWidget);

    await app.press(LogicalKeyboardKey.escape);
    expect(card, findsNothing);
    expect(find.text('preview'), findsNothing);
    expect(repo.state, before);
    await app.close();
  });

  testWidgets('a click elsewhere puts the card away', (tester) async {
    await open(tester);
    await join(tester);
    await tester.tapAt(tester.getCenter(find.text('Update the station list')));
    await app.settle();
    expect(card, findsNothing);
    expect(find.text('preview'), findsNothing);
    await app.close();
  });

  testWidgets('a merge happens on confirm, and is told', (tester) async {
    await open(tester);
    final main = repo.sha('main');
    final wind = repo.sha(PreviewRepo.wind);
    await join(tester);
    await app.tap(confirm('Merge'));
    await app.waitFor(
      find.text('Merged feature/wind-rose into main'),
      brief: true,
    );
    expect(repo.git(['log', '-1', '--format=%P', 'main']), '$main $wind');
    final graph = find.byType(GraphMap);
    expect(tester.widget<GraphMap>(graph).ghosts?.landed, isTrue);
    expect(card, findsNothing);
    expect(find.text('preview'), findsNothing);

    await tester.tap(find.text('Undo'));
    for (var i = 0; i < 400 && repo.sha('main') != main; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(repo.sha('main'), main);
    await app.waitFor(
      find.byWidgetPredicate(
        (w) =>
            w is GraphMap &&
            w.headSha?.value == main &&
            !app.container.read(busyProvider).isBusy,
      ),
      brief: true,
    );
    expect(app.container.read(selectedCommitShaProvider)?.value, main);
    expect(tester.widget<GraphMap>(graph).ghosts, isNull);
    await app.close();
  });

  testWidgets('a rebase switches first, and Undo puts it back', (tester) async {
    await open(tester, clash: false);
    final wind = repo.sha(PreviewRepo.wind);
    await join(tester);
    await app.tap(find.descendant(of: card, matching: find.text('Rebase')));
    await app.waitFor(inCard('No conflicts expected'));
    await app.tap(confirm('Rebase'));
    await app.waitFor(
      find.text('Moved 3 commits on top of main'),
      brief: true,
    );
    expect(repo.sha('${PreviewRepo.wind}~3'), repo.sha('main'));
    expect(repo.git(['branch', '--show-current']), PreviewRepo.wind);
    expect(
      tester.widget<GraphMap>(find.byType(GraphMap)).ghosts?.landed,
      isTrue,
    );

    // The switch before it can be undone too.
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('Moved 3 commits on top of main'),
          matching: find.byType(Row),
        ),
        matching: find.text('Undo'),
      ),
    );
    for (var i = 0; i < 400 && repo.sha(PreviewRepo.wind) != wind; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(repo.sha(PreviewRepo.wind), wind);
    await app.waitFor(sign(PreviewRepo.wind));
    await app.close();
  });

  testWidgets(
    'with rebase.updateRefs it names the branches that move, and Undo '
    'puts them back',
    (tester) async {
      await open(tester, clash: false);
      repo
        ..git(['config', 'rebase.updateRefs', 'true'])
        ..git(['branch', 'sectors', '${PreviewRepo.wind}~1']);
      final before = repo.git(['for-each-ref', 'refs/heads']);
      await join(tester);
      await app.tap(find.descendant(of: card, matching: find.text('Rebase')));
      await app.waitFor(inCard('No conflicts expected'));
      expect(
        find.descendant(
          of: card,
          matching: find.bySemanticsLabel(RegExp('^sectors moves too: ')),
        ),
        findsOneWidget,
      );
      await app.tap(confirm('Rebase'));
      final done = find.text('Moved 3 commits on top of main');
      await app.waitFor(done, brief: true);
      expect(repo.sha('sectors'), repo.sha('${PreviewRepo.wind}~1'));
      expect(repo.sha('${PreviewRepo.wind}~3'), repo.sha('main'));

      await tester.tap(
        find.descendant(
          of: find.ancestor(of: done, matching: find.byType(Row)),
          matching: find.text('Undo'),
        ),
      );
      String now() => repo.git(['for-each-ref', 'refs/heads']);
      for (var i = 0; i < 400 && now() != before; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(now(), before);
      await app.close();
    },
  );

  testWidgets('a branch with merge options of its own promises nothing', (
    tester,
  ) async {
    await open(tester);
    repo.git(['config', 'branch.main.mergeOptions', '--squash']);
    await drag(
      tester,
      tester.getCenter(sign(PreviewRepo.wind)),
      tester.getCenter(sign('main').first),
    );
    await app.waitFor(inCard('main has its own merge options (--squash)'));
    expect(inCard('Conflicts cannot be foreseen'), findsOneWidget);
    expect(inCard('No conflicts expected'), findsNothing);
    expect(find.text('preview'), findsNothing);
    final main = repo.sha('main');
    await app.tap(confirm('Merge'));
    await app.waitFor(
      find.text(
        'Ran the merge of feature/wind-rose with the options of main '
        '(--squash)',
      ),
      brief: true,
    );
    expect(repo.sha('main'), main);
    expect(repo.git(['diff', '--cached', '--name-only']), isNotEmpty);
    await app.close();
  });

  testWidgets('a conflict opens where conflicts are solved', (tester) async {
    await open(tester);
    await join(tester);
    await app.tap(find.descendant(of: card, matching: find.text('Rebase')));
    await app.waitFor(inCard('1 conflict expected'));
    await app.tap(confirm('Rebase'));
    await app.waitFor(find.byType(ConflictResolutionPanel));
    expect(find.textContaining('units.ts'), findsWidgets);
    expect(
      tester.widget<GraphMap>(find.byType(GraphMap)).ghosts?.landed,
      isNot(true),
    );
    await app.close();
  });

  testWidgets('a branch that moved meanwhile is shown before anything runs', (
    tester,
  ) async {
    await open(tester);
    await join(tester);
    repo.git(['update-ref', 'refs/heads/${PreviewRepo.wind}', 'main~1']);
    final before = repo.state;
    await app.tap(confirm('Merge'));
    await app.waitFor(inCard('main already has everything'));
    expect(repo.state, before);
    expect(tester.widget<AppButton>(confirm('Merge')).onPressed, isNull);
    await app.close();
  });

  testWidgets('what cannot take a sign says why', (tester) async {
    await open(tester);
    final mouse = await lift(tester, tester.getCenter(sign(PreviewRepo.wind)));
    await mouse.moveTo(tester.getCenter(sign('v2.4.0')));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('v2.4.0 is a tag: it never moves.'), findsOneWidget);
    await app.press(LogicalKeyboardKey.escape);
    expect(find.text('v2.4.0 is a tag: it never moves.'), findsNothing);
    await mouse.moveTo(tester.getCenter(sign('main').first));
    await mouse.up();
    await app.settle();
    expect(card, findsNothing);
    await app.close();
  });

  testWidgets('a drag near an edge scrolls the graph', (tester) async {
    await open(tester, size: const Size(1000, 440));
    final list = tester.widget<GraphMap>(find.byType(GraphMap)).controller;
    expect(list.offset, 0);
    final mouse = await lift(tester, tester.getCenter(sign(PreviewRepo.wind)));
    await mouse.moveTo(tester.getRect(find.byType(GraphMap)).bottomCenter);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final down = list.offset;
    expect(down, greaterThan(100));
    await mouse.moveTo(tester.getRect(find.byType(GraphMap)).topCenter);
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(list.offset, lessThan(down));
    // The row it was taken from may have gone and come back.
    await mouse.moveTo(tester.getCenter(sign('main').first));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await app.waitFor(inCard('No conflicts expected'));
    await app.close();
  });

  testWidgets('the menu of a sign opens it, by mouse and by keyboard', (
    tester,
  ) async {
    await open(tester);
    const item = 'Merge or move feature/wind-rose…';
    await app.rightClick(sign(PreviewRepo.wind));
    await app.tap(find.text(item));
    await app.waitFor(inCard('Merge into main'));
    await app.press(LogicalKeyboardKey.escape);
    expect(card, findsNothing);

    // The keys are back on the rows: the first row, then its sign.
    await app.press(LogicalKeyboardKey.home);
    await app.press(LogicalKeyboardKey.arrowRight);
    await app.press(LogicalKeyboardKey.f10, shift: true);
    await app.waitFor(find.text(item));
    await app.press(LogicalKeyboardKey.arrowDown);
    await app.press(LogicalKeyboardKey.enter);
    await app.waitFor(inCard('Merge into main'));
    await app.press(LogicalKeyboardKey.escape);
    expect(card, findsNothing);
    await app.close();
  });

  testWidgets('a stop dropped on the current branch copies its commit', (
    tester,
  ) async {
    await open(tester);
    final row = tester.getCenter(find.text(PreviewRepo.last));
    final stops = find.byWidgetPredicate(
      (w) => w is MouseRegion && w.cursor == SystemMouseCursors.grab,
    );
    final from = [
      for (var i = 0; i < stops.evaluate().length; i++)
        tester.getCenter(stops.at(i)),
    ].firstWhere((at) => (at.dy - row.dy).abs() < 4);
    await drag(tester, from, tester.getCenter(sign('main').first));
    await app.waitFor(inCard('No conflicts expected'));
    expect(inCard('Copy onto main'), findsOneWidget);
    await app.tap(confirm('Cherry-pick'));
    await app.waitFor(
      find.text('Copied “${PreviewRepo.last}” onto main'),
      brief: true,
    );
    expect(repo.git(['log', '-1', '--format=%s', 'main']), PreviewRepo.last);
    await app.close();
  });

  testWidgets('the keys alone open it, choose and confirm', (tester) async {
    await open(tester);
    await app.press(LogicalKeyboardKey.keyP, control: true);
    await tester.enterText(find.byType(TextField).last, 'merge or move');
    await app.settle();
    await app.press(LogicalKeyboardKey.enter);
    // Without a drag the current branch goes to another one.
    await app.waitFor(inCard('Merge into feature/wind-rose'));
    await app.waitFor(inCard('Switches to feature/wind-rose first'));

    await app.press(LogicalKeyboardKey.enter);
    await app.waitFor(find.text('Choose the other branch'));
    await app.press(LogicalKeyboardKey.escape);
    expect(card, findsOneWidget);
    await app.press(LogicalKeyboardKey.tab);
    await app.press(LogicalKeyboardKey.enter);
    await app.waitFor(inCard('Merge into main'));
    await app.waitFor(inCard('No conflicts expected'));
    String? focused() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<AppButton>()
        ?.label;
    for (var i = 0; i < 8 && focused() != 'Merge'; i++) {
      await app.press(LogicalKeyboardKey.tab);
    }
    await app.press(LogicalKeyboardKey.enter);
    await app.waitFor(
      find.text('Merged feature/wind-rose into main'),
      brief: true,
    );
    await app.close();
  });
}
