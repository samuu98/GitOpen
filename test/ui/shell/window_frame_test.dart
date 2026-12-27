import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Image;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/ui/command_palette/command_palette.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/file_history/file_history_view.dart';
import 'package:gitopen/ui/operations/activity_panel.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/shell/repo_selector.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';
import 'package:gitopen/ui/shell/side_rail.dart';
import 'package:gitopen/ui/shell/top_bar.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/working_copy_panel.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/changes_window.dart' show throwawayRepo;
import '../../_helpers/screenshot.dart';

/// Whether the focus is on [widget] or on something in it.
bool _focusIsIn(Finder widget) {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  final target = widget.evaluate().single;
  var found = false;
  focused.visitAncestorElements((element) {
    found = element == target;
    return !found;
  });
  return found;
}

void main() {
  late Directory root;

  setUpAll(() async {
    await loadAppFonts();
    root = Directory.systemTemp.createTempSync('gitopen_frame');
    void git(String repo, List<String> args) {
      final result = Process.runSync(
        'git',
        [
          '-c', 'user.name=Ada', '-c', 'user.email=ada@meridian.dev', //
          ...args,
        ],
        workingDirectory: '${root.path}/$repo',
      );
      if (result.exitCode != 0) throw StateError('$args: ${result.stderr}');
    }

    for (final repo in ['one', 'two', 'clash', 'sync']) {
      Directory('${root.path}/$repo').createSync();
      git(repo, ['init', '-q', '-b', 'main']);
      File('${root.path}/$repo/a.txt').writeAsStringSync('a\n');
      git(repo, ['add', '-A']);
      git(repo, ['commit', '-q', '-m', 'Start $repo']);
      git(repo, ['commit', '-q', '--allow-empty', '-m', 'Second step']);
    }
    git('sync', ['remote', 'add', 'origin', '../two']);
    git('sync', ['update-ref', 'refs/remotes/origin/main', 'main']);
    git('sync', ['branch', '-u', 'origin/main']);
    File('${root.path}/sync/a.txt').writeAsStringSync('changed\n');
    git('one', ['branch', 'feature/wind-rose']);
    git('one', ['branch', 'fix/clock']);
    git('one', ['tag', 'v1.0.0']);
    File('${root.path}/one/a.txt').writeAsStringSync('b\n');
    git('one', ['stash', '-q']);
    File('${root.path}/one/a.txt').writeAsStringSync('c\n');

    git('clash', ['switch', '-q', '-c', 'other']);
    File('${root.path}/clash/a.txt').writeAsStringSync('theirs\n');
    git('clash', ['commit', '-q', '-am', 'Theirs']);
    git('clash', ['switch', '-q', 'main']);
    File('${root.path}/clash/a.txt').writeAsStringSync('ours\n');
    git('clash', ['commit', '-q', '-am', 'Ours']);
    // It stops on the conflict.
    expect(() => git('clash', ['merge', '-q', 'other']), throwsStateError);
  });
  tearDownAll(() {
    if (Platform.isWindows) {
      Process.runSync('attrib', ['-R', '${root.path}\\*', '/S', '/D']);
    }
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      stderr.writeln('repositories not removed: $e');
    }
  });

  /// Runs [body] in the window of [repo].
  void inWindow(
    String name,
    Future<void> Function(AppWindow app) body, {
    String repo = 'one',
  }) => testWidgets(name, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final app = await AppWindow.open(
        tester,
        size: const Size(1440, 900),
        theme: AppTheme.light,
        repoPath: '${root.path}/$repo',
      );
      await app.waitFor(find.text('Second step'));
      await body(app);
      await app.close();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  final search = find.descendant(
    of: find.byWidgetPredicate(
      (w) => w is SearchBox && w.hint.startsWith('Search'),
    ),
    matching: find.byType(TextField),
  );
  final filter = find.descendant(
    of: find.byWidgetPredicate(
      (w) => w is SearchBox && w.hint.startsWith('Filter'),
    ),
    matching: find.byType(TextField),
  );
  final lens = find.byTooltip('Filter branches and tags');
  Finder railItem(String label) => find.bySemanticsLabel(RegExp('^$label'));
  MainView viewOf(AppWindow app) => app.container.read(mainViewProvider);
  String textOf(AppWindow app, Finder field) =>
      app.tester.widget<TextField>(field).controller!.text;

  group('bar', () {
    inWindow('its empty parts move and maximize the window', (app) async {
      final box = app.tester.getRect(find.byType(CommitGraphSearchField));
      for (final x in [box.left - 20, box.right + 20]) {
        app.nativeCalls.clear();
        final drag = await app.tester.startGesture(Offset(x, 20));
        await drag.moveBy(const Offset(40, 10));
        await drag.up();
        await app.settle();
        expect(app.nativeCalls, ['startDragging'], reason: 'at $x');

        app.nativeCalls.clear();
        await app.tester.tapAt(Offset(x, 20));
        await app.tester.pump(const Duration(milliseconds: 80));
        await app.tester.tapAt(Offset(x, 20));
        await app.settle();
        expect(app.nativeCalls, ['maximizeOrRestore'], reason: 'at $x');
      }
    });

    inWindow('selecting in the search never moves the window', (app) async {
      await app.tester.enterText(search, 'step');
      app.nativeCalls.clear();
      final box = app.tester.getRect(search);
      final drag = await app.tester.startGesture(
        box.centerLeft + const Offset(2, 0),
        kind: PointerDeviceKind.mouse,
      );
      await app.tester.pump(const Duration(milliseconds: 100));
      await drag.moveBy(const Offset(60, 0));
      await drag.up();
      await app.settle();
      expect(app.nativeCalls, isEmpty);
      expect(
        app.tester.widget<TextField>(search).controller!.selection.isCollapsed,
        isFalse,
      );
      // The search must be over before the window goes.
      await app.waitFor(find.text('Second step'));
    });

    inWindow('large text in the smallest window keeps the name', (app) async {
      final tester = app.tester;
      tester.view.physicalSize = const Size(800, 500);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await app.settle();
      final name = find.descendant(
        of: find.byType(RepoSelector),
        matching: find.byType(RichText),
      );
      expect(tester.getSize(name.first).width, greaterThan(80));
    });

    inWindow('a new failure closes the switcher only once', (app) async {
      final ops = app.container.read(operationsProvider.notifier);
      final chooser = app.container.read(repoPopoverProvider);
      await app.tap(find.byType(RepoSelector));
      final id = ops.start(OpKind.other, 'Open station');
      expect(chooser.isShowing, isTrue);
      ops.finishFailure(id, 'The folder is not readable.');
      await app.settle();
      expect(find.byType(RepoTreePopover), findsNothing);
      await app.tap(find.byType(RepoSelector));
      ops.finishSuccess(ops.start(OpKind.other, 'Refresh'));
      expect(chooser.isShowing, isTrue);
    });

    inWindow('the window buttons work', (app) async {
      for (final (label, call) in [
        ('Minimize', 'minimize'),
        ('Maximize', 'maximizeOrRestore'),
        ('Close', 'close'),
      ]) {
        app.nativeCalls.clear();
        await app.tap(find.bySemanticsLabel(label));
        expect(app.nativeCalls, [call]);
      }
    });

    inWindow('Ctrl+T opens the repositories with the focus, and Esc closes '
        'them and gives it back', (app) async {
      await app.press(LogicalKeyboardKey.keyF, control: true);
      await app.press(LogicalKeyboardKey.keyT, control: true);
      expect(find.byType(RepoTreePopover), findsOneWidget);
      expect(_focusIsIn(find.byType(RepoTreePopover)), isTrue);
      await app.press(LogicalKeyboardKey.escape);
      expect(find.byType(RepoTreePopover), findsNothing);
      expect(app.tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    });

    inWindow('the repository popover reopens while closing', (app) async {
      await app.press(LogicalKeyboardKey.keyF, control: true);
      await app.press(LogicalKeyboardKey.keyT, control: true);
      final popover = find.byType(RepoTreePopover);
      // Even if the next frame comes after the end of the exit.
      for (final delay in [Duration.zero, const Duration(milliseconds: 100)]) {
        await app.tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await app.tester.pump();
        await app.tester.pump(const Duration(milliseconds: 60));
        expect(popover, findsOneWidget);
        await app.tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await app.tester.sendKeyEvent(LogicalKeyboardKey.keyT);
        await app.tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await app.tester.pump(delay);
        await app.tester.pump();
        expect(_focusIsIn(popover), isTrue);
        await app.settle();
      }
      await app.tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await app.tester.pump();
      await app.tester.pump(const Duration(milliseconds: 120));
      expect(popover, findsNothing);
      expect(app.tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    });

    inWindow('the shortcut of a page leads into its list, whose row shows it', (
      app,
    ) async {
      String? focused() => FocusManager.instance.primaryFocus?.debugLabel;
      List<CommitRow> ringed() => [
        for (final row in app.tester.widgetList<CommitRow>(
          find.byType(CommitRow),
        ))
          if (row.showFocus) row,
      ];
      await app.waitFor(find.byType(CommitRow));

      await app.press(LogicalKeyboardKey.digit2, control: true);
      await app.waitFor(find.byType(WorkingCopyPanel));
      await app.settle();
      expect(focused(), 'changes');

      await app.press(LogicalKeyboardKey.digit1, control: true);
      await app.waitFor(find.byType(CommitRow));
      await app.settle();
      expect(focused(), 'commits');
      expect(ringed(), hasLength(1));

      // A click needs no ring, until the keys go on from it.
      await app.tap(find.byType(CommitRow).last);
      expect(ringed(), isEmpty);
      await app.press(LogicalKeyboardKey.arrowUp);
      expect(ringed(), hasLength(1));
      await app.tap(find.byType(CommitRow).last);
      await app.press(LogicalKeyboardKey.digit1, control: true);
      await app.settle();
      expect(ringed(), hasLength(1));

      // Also from a field, and into a page the app does not know.
      await app.press(LogicalKeyboardKey.keyF, control: true);
      await app.press(LogicalKeyboardKey.digit4, control: true);
      await app.settle();
      expect(viewOf(app), MainView.activity);
      expect(_focusIsIn(find.byType(SideRail)), isFalse);
      expect(_focusIsIn(find.byType(TopBar)), isFalse);
    });

    group('the list that comes late', () {
      final list = find.descendant(
        of: find.byType(ActivityPanel),
        matching: find.byType(ListView),
      );

      /// Opens Activity with its shortcut, and waits longer than any list
      /// takes.
      Future<void> goThere(AppWindow app) async {
        await app.press(LogicalKeyboardKey.digit4, control: true);
        for (var i = 0; i < 80; i++) {
          app.tester.binding.scheduleFrame();
          await app.tester.pump(const Duration(milliseconds: 16));
        }
        expect(list, findsNothing);
        // Enter must not press a button nobody chose.
        expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());
      }

      Future<void> fill(AppWindow app) async {
        final ops = app.container.read(operationsProvider.notifier);
        ops.finishSuccess(ops.start(OpKind.fetch, 'Fetching origin'));
        await app.settle();
      }

      inWindow('has the focus when it is there', (app) async {
        await goThere(app);
        await fill(app);
        expect(_focusIsIn(list), isTrue);
      });

      inWindow('leaves it to who pressed a key meanwhile', (app) async {
        await goThere(app);
        await app.press(LogicalKeyboardKey.arrowDown);
        await fill(app);
        expect(list, findsOneWidget);
        expect(_focusIsIn(list), isFalse);
      });

      inWindow('leaves it where the person put it', (app) async {
        await goThere(app);
        await app.tap(search);
        await fill(app);
        expect(_focusIsIn(search), isTrue);
      });

      inWindow('leaves it to who left the page', (app) async {
        await goThere(app);
        app.container.read(settingsOpenProvider.notifier).state = true;
        await app.settle();
        app.container.read(settingsOpenProvider.notifier).state = false;
        await fill(app);
        expect(list, findsOneWidget);
        expect(_focusIsIn(list), isFalse);
      });
    });

    inWindow('Ctrl+R shows what a terminal did', (app) async {
      final sha = Process.runSync('git', [
        'rev-parse', 'HEAD', //
      ], workingDirectory: '${root.path}/one').stdout.toString().trim();
      final merging = File('${root.path}/one/.git/MERGE_HEAD');
      await app.tester.runAsync(() async {
        await app.container
            .read(appSettingsProvider.notifier)
            .setAutoRefresh(false);
      });
      await app.settle();
      try {
        merging.writeAsStringSync('$sha\n');
        await app.press(LogicalKeyboardKey.keyR, control: true);
        await app.waitFor(find.textContaining(RegExp('[Mm]erg')));
      } finally {
        merging.deleteSync();
      }
      await app.press(LogicalKeyboardKey.keyR, control: true);
      await app.waitFor(find.text('Second step'));
      expect(find.textContaining(RegExp('Merg')), findsNothing);
    });

    inWindow('no shortcut acts while a merge runs', (app) async {
      final repo = app.container.read(activeWorkspaceIdProvider)!;
      final busy = app.container.read(busyProvider.notifier)
        ..begin('${repo.value}/merge', 'Merging');
      await app.tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await app.tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await app.tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await app.settle();
      await app.press(LogicalKeyboardKey.digit2, control: true);
      expect(viewOf(app), MainView.graph);
      busy.end('${repo.value}/merge');
      await app.settle();
      await app.press(LogicalKeyboardKey.digit2, control: true);
      expect(viewOf(app), MainView.changes);
    });
  });

  group('search', () {
    void filters() {
      for (final prefix in ['author:', 'touches:', 'after:', 'before:']) {
        expect(find.textContaining(prefix), findsWidgets, reason: prefix);
      }
    }

    inWindow('shows the supported filters on focus', (app) async {
      await app.press(LogicalKeyboardKey.keyF, control: true);
      filters();
      await app.press(LogicalKeyboardKey.escape);
      expect(find.textContaining('touches:'), findsNothing);
    });

    inWindow('explains an invalid date and applies the corrected search', (
      app,
    ) async {
      await app.tester.enterText(search, 'before:2026-02-30');
      await app.press(LogicalKeyboardKey.enter);
      await app.waitFor(find.textContaining(RegExp('No commits|needs a date')));
      expect(find.textContaining('before:2026-12-26'), findsOne);
      await app.tester.enterText(search, 'before:2000-01-01');
      await app.press(LogicalKeyboardKey.enter);
      await app.waitFor(find.text('No commits match the search'));
      expect(find.textContaining('needs a date'), findsNothing);
    });

    inWindow('explains unsupported filters and leaves plain messages alone', (
      app,
    ) async {
      for (final term in ['path:missing', 'since:', 'author:Ada until:May']) {
        await app.tester.enterText(search, term);
        await app.press(LogicalKeyboardKey.enter);
        final prefix = term.split(' ').last.split(':').first;
        await app.waitFor(
          find.textContaining(
            RegExp('No commits match|$prefix: is not a filter'),
          ),
        );
        expect(find.text('$prefix: is not a filter'), findsOneWidget);
        expect(find.text('No commits match the search'), findsNothing);
        filters();
      }
      for (final text in ['fix: missing', 'https://example.org', '10:30']) {
        await app.tester.enterText(search, text);
        await app.press(LogicalKeyboardKey.enter);
        await app.waitFor(find.text('No commits match the search'));
        expect(find.textContaining('is not a filter'), findsNothing);
      }
    });

    inWindow('leads to History from any view and stays across them', (
      app,
    ) async {
      await app.press(LogicalKeyboardKey.digit2, control: true);
      expect(viewOf(app), MainView.changes);
      await app.press(LogicalKeyboardKey.keyF, control: true);
      expect(app.tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
      await app.tester.enterText(search, 'second');
      await app.tester.pump();
      expect(viewOf(app), MainView.graph);
      final repo = app.container.read(activeWorkspaceIdProvider)!;
      await app.tester.pump(const Duration(milliseconds: 120));
      expect(app.container.read(commitSearchTextProvider(repo)), 'second');
      // The unfiltered list already contains the matching commit.
      await app.waitFor(
        find.byWidgetPredicate((w) => w is GraphMap && w.nodes.length == 1),
      );
      expect(find.text('Second step'), findsOneWidget);
      expect(viewOf(app), MainView.graph);
      expect(find.text('Start one'), findsNothing);

      await app.press(LogicalKeyboardKey.digit2, control: true);
      await app.waitFor(find.byType(WorkingCopyPanel));
      expect(textOf(app, search), 'second');
      await app.press(LogicalKeyboardKey.digit1, control: true);
      await app.waitFor(find.text('Second step'));
      expect(find.text('Start one'), findsNothing);
    });

    group('its first result', () {
      /// The commits that show the focus, while the list has it.
      List<String> withKeys(AppWindow app) => [
        if (FocusManager.instance.primaryFocus?.debugLabel == 'commits')
          for (final row in app.tester.widgetList<CommitRow>(
            find.byType(CommitRow),
          ))
            if (row.showFocus && row.isSelected) row.node.commit.summary,
      ];
      Future<void> look(AppWindow app, String text) async {
        await app.press(LogicalKeyboardKey.keyF, control: true);
        await app.tester.enterText(search, text);
      }

      inWindow('takes the keys with Down and with Enter', (app) async {
        for (final (key, view) in [
          (LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.digit1),
          (LogicalKeyboardKey.enter, LogicalKeyboardKey.digit2),
        ]) {
          await app.press(view, control: true);
          // Before the search began.
          await look(app, 'start');
          await app.tester.sendKeyEvent(key);
          await app.tester.pump();
          final repo = app.container.read(activeWorkspaceIdProvider)!;
          expect(app.container.read(commitSearchTextProvider(repo)), 'start');
          await app.waitFor(find.text('Start one'));
          expect(withKeys(app), ['Start one'], reason: key.keyLabel);

          // Once it is over.
          await look(app, 's');
          await app.waitFor(find.text('Second step'));
          expect(withKeys(app), isEmpty);
          await app.press(key);
          expect(withKeys(app), ['Second step'], reason: key.keyLabel);
          await app.press(LogicalKeyboardKey.arrowDown);
          expect(withKeys(app), ['Start one']);
          expect(textOf(app, search), 's');
        }
      });

      inWindow('leaves them to who pressed something else', (app) async {
        await look(app, 'start');
        await app.tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await app.press(LogicalKeyboardKey.home);
        await app.waitFor(find.text('Start one'));
        expect(find.text('Second step'), findsNothing);
        expect(_focusIsIn(search), isTrue);

        await app.tester.enterText(search, 'second');
        await app.tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await app.press(LogicalKeyboardKey.escape);
        await app.waitFor(find.text('Start one'));
        expect(textOf(app, search), isEmpty);
        expect(_focusIsIn(search), isTrue);

        // Nothing found: the words are there to change.
        await app.tester.enterText(search, 'nowhere');
        await app.press(LogicalKeyboardKey.enter);
        await app.waitFor(find.text('No commits match the search'));
        expect(_focusIsIn(search), isTrue);
      });
    });

    inWindow('belongs to its repository', (app) async {
      await app.tester.enterText(search, 'second');
      // Switching before the pause of the typing must not lose the text.
      final one = app.container.read(activeWorkspaceIdProvider)!;
      await app.tester.runAsync(() async {
        final two = await app.container
            .read(workspaceManagerProvider.notifier)
            .open('${root.path}/two');
        app.container.read(activeWorkspaceIdProvider.notifier).state =
            two.location.id;
      });
      await app.waitFor(find.text('Start two'));
      expect(textOf(app, search), isEmpty);
      expect(app.container.read(commitSearchTextProvider(one)), 'second');

      app.container.read(activeWorkspaceIdProvider.notifier).state = one;
      await app.waitFor(find.text('Second step'));
      expect(textOf(app, search), 'second');
      expect(find.text('Start one'), findsNothing);
    });

    inWindow('is empty after another view cleared the search', (app) async {
      await app.press(LogicalKeyboardKey.keyF, control: true);
      await app.tester.enterText(search, 'second');
      await app.settle();
      final repo = app.container.read(activeWorkspaceIdProvider)!;
      final text = commitSearchTextProvider(repo);
      await app.waitFor(find.byTooltip('Clear'));
      expect(app.container.read(text), 'second');

      app.container.read(text.notifier).state = '';
      await app.waitFor(find.text('Start one'));
      expect(textOf(app, search), isEmpty);
    });

    inWindow('is cleared by Esc and by its button', (app) async {
      await app.press(LogicalKeyboardKey.keyF, control: true);
      await app.tester.enterText(search, 'second');
      await app.settle();
      await app.press(LogicalKeyboardKey.escape);
      expect(textOf(app, search), isEmpty);
      await app.waitFor(find.text('Start one'));

      await app.tester.enterText(search, 'second');
      await app.settle();
      await app.tap(find.byTooltip('Clear'));
      expect(textOf(app, search), isEmpty);
      await app.waitFor(find.text('Start one'));
      expect(find.byTooltip('Clear'), findsNothing);
    });
  });

  group('drawer', () {
    inWindow('Ctrl+B opens it with the focus, Esc gives it back', (app) async {
      await app.press(LogicalKeyboardKey.keyF, control: true);
      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.waitFor(lens);
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'drawer filter');
      expect(app.tester.getSize(find.byType(Sidebar)).width, 280);

      await app.press(LogicalKeyboardKey.escape);
      expect(find.byType(Sidebar), findsNothing);
      expect(app.tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);

      await app.press(LogicalKeyboardKey.keyB, control: true);
      expect(find.byType(Sidebar), findsOneWidget);
      await app.press(LogicalKeyboardKey.keyB, control: true);
      expect(find.byType(Sidebar), findsNothing);
    });

    inWindow('opens and closes from the rail, closes on a click outside', (
      app,
    ) async {
      await app.tap(railItem('Branches'));
      expect(find.byType(Sidebar), findsOneWidget);
      await app.tap(railItem('Branches'));
      expect(find.byType(Sidebar), findsNothing);

      await app.tap(railItem('Stashes, 1 saved'));
      await app.waitFor(find.textContaining('WIP on main'));
      await app.tester.tapAt(const Offset(1000, 600));
      await app.settle();
      expect(find.byType(Sidebar), findsNothing);
    });

    inWindow('another page closes it, unless it is pinned', (app) async {
      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.waitFor(lens);
      await app.tap(railItem('Changes'));
      expect(viewOf(app), MainView.changes);
      expect(find.byType(Sidebar), findsNothing);

      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.tap(find.byTooltip('Keep open beside the content'));
      await app.tap(railItem('History'));
      expect(viewOf(app), MainView.graph);
      await app.waitFor(find.byType(Sidebar));
    });

    inWindow('Enter goes from the filter to the first result', (app) async {
      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.waitFor(find.text('clock'));
      // A closed folder opens for the results, and is closed again after.
      await app.tap(find.text('feature'));
      expect(find.text('wind-rose'), findsNothing);
      // From the row just clicked, typing is enough.
      await app.press(LogicalKeyboardKey.keyR);
      expect(textOf(app, filter), 'r');
      await app.tester.enterText(filter, 'rose');
      await app.settle();
      expect(find.text('wind-rose'), findsOneWidget);
      expect(find.text('clock'), findsNothing);
      expect(find.textContaining('Tags'), findsNothing);

      await app.tester.testTextInput.receiveAction(TextInputAction.done);
      await app.settle();
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'first result');

      // The menu key opens the menu of that row.
      await app.press(LogicalKeyboardKey.f10, shift: true);
      await app.waitFor(find.text('Merge into current'));
      await app.press(LogicalKeyboardKey.escape);
      expect(find.text('Merge into current'), findsNothing);
      expect(find.byType(Sidebar), findsOneWidget);

      await app.tester.enterText(filter, 'nothing like this');
      await app.settle();
      expect(find.textContaining('Nothing matches'), findsOneWidget);
      await app.press(LogicalKeyboardKey.escape);
      expect(filter, findsNothing);
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.text('clock'), findsOneWidget);
      expect(find.text('wind-rose'), findsNothing);
    });

    inWindow('the pin puts it beside the content', (app) async {
      final graphLeft = app.tester.getTopLeft(find.text('Second step')).dx;
      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.waitFor(lens);
      expect(app.tester.getTopLeft(find.text('Second step')).dx, graphLeft);
      await app.tap(find.byTooltip('Keep open beside the content'));
      expect(
        app.container.read(appSettingsProvider).branchDrawerPinned,
        isTrue,
      );
      expect(
        app.tester.getTopLeft(find.text('Second step')).dx,
        greaterThan(graphLeft + 200),
      );
      // A click on the content leaves it, Ctrl+B does not.
      await app.tester.tapAt(const Offset(1000, 600));
      await app.settle();
      expect(find.byType(Sidebar), findsOneWidget);
      await app.press(LogicalKeyboardKey.keyB, control: true);
      expect(find.byType(Sidebar), findsNothing);
    });

    inWindow('shown pinned already, it closes and goes without an error', (
      app,
    ) async {
      final settings = app.container.read(settingsOpenProvider.notifier)
        ..state = true;
      await app.waitFor(find.byType(SettingsPage));
      await app.tester.runAsync(
        () => app.container
            .read(appSettingsProvider.notifier)
            .toggleBranchDrawerPin(),
      );
      settings.state = false;
      await app.waitFor(find.byType(Sidebar));

      settings.state = true;
      await app.waitFor(find.byType(SettingsPage));
      expect(app.tester.takeException(), isNull);
      expect(find.byType(Sidebar), findsNothing);

      settings.state = false;
      await app.waitFor(find.byType(Sidebar));
      await app.press(LogicalKeyboardKey.keyB, control: true);
      expect(find.byType(Sidebar), findsNothing);
      expect(app.tester.takeException(), isNull);
    });
  });

  group('actions', () {
    inWindow('a repository without remotes is not fetched', (app) async {
      await app.press(LogicalKeyboardKey.f5);
      await app.waitFor(find.textContaining('has no remote'), brief: true);
      expect(
        app.container.read(operationsProvider).map((op) => op.title),
        isNot(contains('Fetching origin')),
      );
    });

    // Everything the old toolbar, menus and status bar did, besides what the
    // rows of the drawer have in their own menus.
    const pull = [
      'Fetch',
      'Pull with a merge',
      'Pull with a rebase',
      'Pull only as a fast-forward',
    ];
    const push = [
      'Force push (--force-with-lease)',
      'Push tags',
      'Push branch…',
    ];
    const branch = [
      'New branch from HEAD…',
      'Switch branch…',
      'Rename current branch…',
      'View reflog',
      'Delete branch…',
      'Delete merged branches…',
    ];
    const stash = [
      'Stash changes…',
      'Apply latest stash',
      'Pop latest stash',
      'View stashes',
    ];
    const repository = [
      'Show in file explorer',
      'Open in terminal',
      'Open repository on remote',
      'Repository details…',
      'Name and email for this repository…',
      'Account: none…',
      'Copy repository path',
    ];

    testWidgets('repository menu edits only the local Git identity', (
      tester,
    ) async {
      final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
      final app = await AppWindow.open(
        tester,
        size: const Size(800, 500),
        theme: AppTheme.light,
        repoPath: repo.path,
      );
      try {
        await app.waitFor(find.text('Start'));
        await app.tap(find.byTooltip('Repository actions'));
        final identity = find.text('Name and email for this repository…');
        expect(identity, findsOneWidget);
        await app.tap(identity);
        await app.waitFor(find.text('Save for this repository'));
        final fields = find.descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(TextField),
        );
        expect(textOf(app, fields.first), 'Test');
        expect(textOf(app, fields.at(1)), 'test@example.com');
        await tester.enterText(fields.first, 'Project author');
        await app.press(LogicalKeyboardKey.tab);
        expect(_focusIsIn(fields.at(1)), isTrue);
        await tester.enterText(fields.at(1), 'author@example.org');
        await app.tap(find.text('Save for this repository'));
        await app.waitFor(find.text('Saved for this repository'), brief: true);
        final local = await tester.runAsync(
          () => app.container.read(gitIdentityServiceProvider).readLocal(repo),
        );
        expect(local, (name: 'Project author', email: 'author@example.org'));
        expect(app.container.read(appSettingsProvider).gitIdentities, isEmpty);
      } finally {
        await app.close();
      }
    });

    inWindow('are all in the palette', (app) async {
      await app.press(LogicalKeyboardKey.keyP, control: true);
      final query = find.descendant(
        of: find.byType(CommandPalette),
        matching: find.byType(TextField),
      );
      for (final action in [
        ...pull, ...push, ...branch, ...stash, ...repository, //
        'Pull', 'Push', 'Commit', 'Commit and push', 'Refresh',
        'Add remote…', 'Create tag…', 'Add worktree…',
        'Search commits', 'History', 'Changes', 'Stashes', 'Activity',
        'All repositories', 'Recover lost work',
        'Authentication and GitHub', 'About and updates',
        'Open or close the branches', 'Checkout fix/clock',
        'Switch repository…', 'Open repository…', 'Open folder of repos…',
        'Clone repository…', 'Open settings',
      ]) {
        await app.tester.enterText(query, action);
        await app.tester.pump();
        expect(
          find.descendant(
            of: find.byType(CommandPalette),
            matching: find.descendant(
              of: find.byType(ListView),
              matching: find.text(action),
            ),
          ),
          findsOneWidget,
          reason: action,
        );
      }
    });

    inWindow('are in the menus, reached with the keyboard', (app) async {
      for (final (menu, entries) in [
        ('Repository actions', repository),
        ('Fetch (F5) and ways to pull', pull),
        ('More push options', push),
      ]) {
        for (var i = 0; !_focusIsIn(find.byTooltip(menu)); i++) {
          expect(i, lessThan(40), reason: '$menu is not a stop of Tab');
          await app.press(LogicalKeyboardKey.tab);
        }
        await app.press(LogicalKeyboardKey.enter);
        for (final entry in entries) {
          expect(find.text(entry), findsOneWidget, reason: '$menu: $entry');
        }
        await app.press(LogicalKeyboardKey.escape);
        expect(find.text(entries.last), findsNothing);
      }

      await app.press(LogicalKeyboardKey.keyB, control: true);
      for (final (menu, entries) in [
        ('Branch actions', branch),
        ('Stash actions', stash),
      ]) {
        await app.tap(find.byTooltip(menu));
        for (final entry in entries) {
          expect(find.text(entry), findsOneWidget, reason: '$menu: $entry');
        }
        await app.press(LogicalKeyboardKey.escape);
      }
    });

    inWindow('typing shows the palette from its first result', (app) async {
      await app.press(LogicalKeyboardKey.keyP, control: true);
      for (var i = 0; i < 40; i++) {
        await app.tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      await app.settle();
      final position = Scrollable.of(
        app.tester.element(
          find
              .descendant(
                of: find.descendant(
                  of: find.byType(CommandPalette),
                  matching: find.byType(ListView),
                ),
                matching: find.byType(InkWell),
              )
              .first,
        ),
      ).position;
      expect(position.pixels, greaterThan(0));
      await app.tester.enterText(
        find.descendant(
          of: find.byType(CommandPalette),
          matching: find.byType(TextField),
        ),
        'e',
      );
      await app.settle();
      expect(position.pixels, 0);
    });

    inWindow('run from the palette', (app) async {
      await app.press(LogicalKeyboardKey.keyP, control: true);
      await app.tester.enterText(
        find.descendant(
          of: find.byType(CommandPalette),
          matching: find.byType(TextField),
        ),
        'activity',
      );
      await app.settle();
      await app.press(LogicalKeyboardKey.enter);
      expect(viewOf(app), MainView.activity);
    });

    Future<void> runFromPalette(AppWindow app, String action) async {
      await app.press(LogicalKeyboardKey.keyP, control: true);
      await app.tester.enterText(
        find.descendant(
          of: find.byType(CommandPalette),
          matching: find.byType(TextField),
        ),
        action,
      );
      await app.settle();
      await app.tap(
        find.descendant(
          of: find.byType(CommandPalette),
          matching: find.descendant(
            of: find.byType(ListView),
            matching: find.text(action),
          ),
        ),
      );
    }

    inWindow('Pull and Push of the palette ask as the bar does', (app) async {
      for (final (action, question) in [
        ('Pull', 'Pull origin/main into main?'),
        ('Push', 'Push to origin?'),
      ]) {
        await runFromPalette(app, action);
        await app.waitFor(find.text(question));
        await app.tap(find.text('Cancel'));
        expect(app.container.read(operationsProvider), isEmpty);
      }
    }, repo: 'sync');

    inWindow('question mark opens live keys outside a text field', (app) async {
      Future<void> question() async {
        await app.tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await app.tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '?');
        await app.tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await app.settle();
      }

      await app.press(LogicalKeyboardKey.keyM, control: true, shift: true);
      await app.waitFor(find.text('Amend'));
      await question();
      expect(find.byType(SettingsPage), findsNothing);
      await app.press(LogicalKeyboardKey.digit2, control: true);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'changes');
      await question();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('Ctrl+Shift+M'), findsOneWidget);
    });

    inWindow('Keyboard shortcuts jumps to keys from open settings', (
      app,
    ) async {
      await app.press(LogicalKeyboardKey.comma, control: true);
      await app.press(LogicalKeyboardKey.keyP, control: true);
      await app.tester.enterText(
        find.descendant(
          of: find.byType(CommandPalette),
          matching: find.byType(TextField),
        ),
        'keyboard shortcuts',
      );
      await app.settle();
      expect(find.text('Keyboard shortcuts'), findsOneWidget);
      await app.press(LogicalKeyboardKey.enter);
      expect(find.text('Ctrl+Shift+M'), findsOneWidget);
    });

    inWindow('daily keys open the same questions and change the draft', (
      app,
    ) async {
      Future<void> chord(LogicalKeyboardKey key) =>
          app.press(key, control: true, shift: true);
      await chord(LogicalKeyboardKey.keyM);
      expect(viewOf(app), MainView.changes);
      await app.waitFor(find.text('Amend'));
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'commit message');
      final id = app.container.read(activeWorkspaceIdProvider)!;
      bool amend() => app.container.read(commitDraftsProvider)[id.value]!.amend;
      await app.tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await app.tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await app.tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await app.tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA);
      await app.tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await app.tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await app.tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await app.settle();
      expect(amend(), isTrue);
      await runFromPalette(app, 'Amend');
      expect(amend(), isFalse);
      final repo = app.container.read(workspaceManagerProvider).single.location;
      await app.container
          .read(commitActionProvider.notifier)
          .hold(repo, () => chord(LogicalKeyboardKey.keyA));
      expect(amend(), isFalse, reason: 'the draft is being committed');
      for (final (key, title) in [
        (LogicalKeyboardKey.keyP, 'Push to origin?'),
        (LogicalKeyboardKey.keyL, 'Pull origin/main into main?'),
        (LogicalKeyboardKey.keyN, 'New branch'),
        (LogicalKeyboardKey.keyS, 'Stash changes'),
      ]) {
        await chord(key);
        await app.waitFor(find.text(title));
        await app.press(LogicalKeyboardKey.escape);
      }
      expect(app.container.read(operationsProvider), isEmpty);
    }, repo: 'sync');

    inWindow('the palette and tips follow the current shortcuts', (app) async {
      await app.tester.runAsync(
        () => app.container
            .read(appSettingsProvider.notifier)
            .setKeybinding('push', LogicalKeySet(LogicalKeyboardKey.f6)),
      );
      await app.press(LogicalKeyboardKey.keyB, control: true);
      await app.waitFor(find.byTooltip('Branch actions'));
      for (final tip in [
        'New branch from HEAD… (Ctrl+Shift+N)',
        'Stash changes… (Ctrl+Shift+S)',
        'Push to origin (F6)',
      ]) {
        expect(find.byTooltip(tip), findsOneWidget, reason: tip);
      }
      await app.press(LogicalKeyboardKey.escape);
      await app.press(LogicalKeyboardKey.keyP, control: true);
      final palette = find.byType(CommandPalette);
      for (final (action, key) in [
        ('Push', 'F6'),
        ('Pull', 'Ctrl+Shift+L'),
        ('Fetch', 'F5'),
        ('New branch from HEAD…', 'Ctrl+Shift+N'),
        ('Stash changes…', 'Ctrl+Shift+S'),
        ('Amend', 'Ctrl+Shift+A'),
        ('Go to the commit message', 'Ctrl+Shift+M'),
      ]) {
        await app.tester.enterText(
          find.descendant(of: palette, matching: find.byType(TextField)),
          action,
        );
        await app.tester.pump();
        expect(
          find.descendant(of: palette, matching: find.text(key)),
          findsOneWidget,
          reason: action,
        );
      }
    });

    inWindow('Commit from another view leads to the message', (app) async {
      Future<void> commit() =>
          app.press(LogicalKeyboardKey.enter, control: true);
      Future<void> leadsToTheMessage(String from) async {
        await app.waitFor(find.byType(WorkingCopyPanel));
        expect(viewOf(app), MainView.changes, reason: from);
        expect(
          FocusManager.instance.primaryFocus!.debugLabel,
          'commit message',
          reason: from,
        );
        expect(app.container.read(operationsProvider), isEmpty, reason: from);
      }

      await commit();
      await leadsToTheMessage('History');

      app.container.read(settingsOpenProvider.notifier).state = true;
      await app.waitFor(find.byType(SettingsPage));
      await commit();
      expect(find.byType(SettingsPage), findsNothing);
      await leadsToTheMessage('the settings');

      // The history of a file keeps Changes under it.
      app.container
          .read(fileHistoryRequestProvider.notifier)
          .state = FileHistoryRequest(
        repo: app.container.read(workspaceManagerProvider).single.location,
        path: 'a.txt',
        back: MainView.changes,
      );
      app.container.read(mainViewProvider.notifier).state =
          MainView.fileHistory;
      await app.waitFor(find.byType(FileHistoryView));
      await commit();
      expect(find.byType(FileHistoryView), findsNothing);
      await leadsToTheMessage('the history of a file');

      for (final action in ['Commit', 'Commit and push']) {
        await app.press(LogicalKeyboardKey.digit1, control: true);
        await app.waitFor(find.text('Second step'));
        await runFromPalette(app, action);
        await leadsToTheMessage(action);
      }

      // Here already, it says what is missing.
      await runFromPalette(app, 'Commit');
      expect(find.textContaining('Nothing taken yet: '), findsOneWidget);
    });

    inWindow('Commit says that a conflict comes first', (app) async {
      // The conflict takes the focus only after a case that used the keys, and
      // has a Ctrl+Enter of its own.
      final focus = FocusManager.instance.primaryFocus;
      if (focus is! FocusScopeNode) focus?.unfocus();
      await app.settle();
      await app.press(LogicalKeyboardKey.enter, control: true);
      expect(viewOf(app), MainView.changes);
      expect(app.container.read(operationsProvider), isEmpty);
      // The conflict has a Ctrl+Enter of its own.
      await runFromPalette(app, 'Commit');
      expect(
        find.text('Solve the files in conflict before committing.'),
        findsOneWidget,
      );
    }, repo: 'clash');
  });

  inWindow('a toast sits above the foot and leads to Activity', (app) async {
    final id = app.container
        .read(operationsProvider.notifier)
        .start(OpKind.other, 'Fetching origin');
    await app.settle();
    final toast = find.text('Fetching origin');
    expect(railItem('Activity, 1 running'), findsOneWidget);
    expect(
      app.tester.getRect(toast).bottom,
      lessThan(app.tester.getTopLeft(find.byType(StatusBar)).dy),
    );
    await app.tester.tap(toast);
    await app.settle();
    expect(viewOf(app), MainView.activity);
    app.container.read(operationsProvider.notifier).finishSuccess(id);
    await app.settle();
  });

  inWindow('a toast offers Cancel only for what can be cancelled', (app) async {
    final operations = app.container.read(operationsProvider.notifier);
    final fixed = operations.start(OpKind.other, 'Reading refs');
    await app.settle();
    expect(find.text('Reading refs'), findsOneWidget);
    expect(find.byTooltip('Cancel'), findsNothing);

    var cancelled = false;
    operations.start(
      OpKind.fetch,
      'Fetching origin',
      onCancel: () => cancelled = true,
    );
    await app.settle();
    await app.tester.tap(find.byTooltip('Cancel'));
    await app.settle();
    expect(cancelled, isTrue);
    operations.finishSuccess(fixed);
    await app.settle();
  });

  group('rail', () {
    inWindow('is one stop of Tab, with the arrows inside', (app) async {
      expect(railItem('Changes, 1 file changed'), findsOneWidget);
      while (!app.hasFocus(LineIcons.history)) {
        await app.press(LogicalKeyboardKey.tab);
      }
      await app.press(LogicalKeyboardKey.arrowDown);
      expect(app.hasFocus(LineIcons.changes), isTrue);
      await app.press(LogicalKeyboardKey.enter);
      expect(viewOf(app), MainView.changes);
      await app.press(LogicalKeyboardKey.end);
      expect(app.hasFocus(LineIcons.settings), isTrue);
      await app.press(LogicalKeyboardKey.arrowDown);
      expect(app.hasFocus(LineIcons.history), isTrue);
      await app.press(LogicalKeyboardKey.tab);
      expect(
        FocusManager.instance.primaryFocus!.debugLabel,
        isNot(startsWith('rail')),
      );
    });

    inWindow('what is in the repository popover has its tooltip', (app) async {
      await app.tap(find.byType(RepoSelector));
      final bin = find.descendant(
        of: find.byType(RepoTreePopover),
        matching: find.byIcon(Icons.delete_outline),
      );
      final mouse = await app.tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(app.tester.getCenter(bin));
      await app.tester.pump(const Duration(seconds: 2));
      await app.settle();
      expect(app.tester.takeException(), isNull);
      expect(
        find.text('Remove from this list only: the files stay on disk'),
        findsOneWidget,
      );
      await mouse.removePointer();
      await app.tap(bin);
      expect(find.text('Remove repository?'), findsOneWidget);
      await app.tap(find.text('Cancel'));
    });

    inWindow('the views have shortcuts, from the settings too', (app) async {
      app.container.read(settingsOpenProvider.notifier).state = true;
      await app.waitFor(find.byType(SettingsPage));
      await app.press(LogicalKeyboardKey.digit4, control: true);
      expect(viewOf(app), MainView.activity);
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.text('Activity'), findsOneWidget);
      // No GitHub origin and no LFS: their views have no place.
      await app.press(LogicalKeyboardKey.digit3, control: true);
      await app.press(LogicalKeyboardKey.digit5, control: true);
      expect(viewOf(app), MainView.activity);
    });
  });
}
