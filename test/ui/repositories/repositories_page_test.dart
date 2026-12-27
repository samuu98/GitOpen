import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/repositories/repositories_page.dart';
import 'package:gitopen/ui/repositories/repository_row.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/repo_list.dart';
import '../../_helpers/screenshot.dart';

final _sha = CommitSha('4f1c2d9e8b7a6c5d4e3f2a1b0c9d8e7f6a5b4c3d');

void main() {
  setUpAll(loadAppFonts);

  MainView viewOf(AppWindow app) => app.container.read(mainViewProvider);
  Finder row(String name) => find.byWidgetPredicate(
    (w) => w is RepositoryRow && w.repo.displayName == name,
  );
  Finder inRow(String name, Finder what) =>
      find.descendant(of: row(name), matching: what);
  List<String> order(AppWindow app) {
    final rows = app.tester
        .widgetList<RepositoryRow>(find.byType(RepositoryRow))
        .toList();
    return [for (final row in rows) row.repo.displayName];
  }

  RowPart? focusOf(AppWindow app, String name) =>
      app.tester.widget<RepositoryRow>(row(name)).focused;

  void inWindow(
    String name,
    Future<void> Function(WidgetTester tester) body,
  ) => testWidgets(name, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  /// The page over an invented list, with no repository open.
  Future<AppWindow> openList(
    WidgetTester tester,
    Map<String, List<RepoLocation>> byFolder,
    FakeGlanceReader reader, {
    Size size = const Size(1000, 700),
  }) async {
    final app = await AppWindow.open(
      tester,
      size: size,
      theme: AppTheme.light,
      overrides: [
        repoTreeStoreProvider.overrideWithValue(FakeRepoList(byFolder)),
        repoGlanceReaderProvider.overrideWithValue(reader),
      ],
    );
    await tester.runAsync(
      () => app.container.read(repoOrganizerProvider.notifier).refresh(),
    );
    await app.settle();
    await app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
    await app.settle();
    expect(find.byType(RepositoriesPage), findsOneWidget);
    return app;
  }

  testWidgets('the menu of a long list fits the smallest window', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final app = await openList(
      tester,
      {
        '': [for (var i = 0; i < 20; i++) listedRepo('buoy-$i')],
      },
      FakeGlanceReader(const {}),
      size: const Size(800, 500),
    );
    await app.press(LogicalKeyboardKey.keyT, control: true);
    expect(
      tester.getRect(find.text('Clone repository…')).bottom,
      lessThan(500),
    );
    await app.close();
  });

  group('a list', () {
    final atlas = listedRepo('atlas');
    final beacon = listedRepo('beacon');
    final compass = listedRepo('compass');
    final delta = listedRepo('delta');
    final ember = listedRepo('ember');
    final list = {
      '': [atlas, beacon],
      'Clients': [compass, delta, ember],
    };
    Map<String, RepoGlance> glances() => {
      'atlas': RepoSeen(
        atlas,
        branch: 'main',
        headSha: _sha,
        upstream: 'origin/main',
      ),
      'beacon': RepoSeen(
        beacon,
        branch: 'feature/lamp',
        headSha: _sha,
        upstream: 'origin/feature/lamp',
        changed: 3,
        ahead: 2,
        behind: 14,
      ),
      'compass': RepoSeen(
        compass,
        headSha: _sha,
        isDetached: true,
        operation: InProgressOp.rebase,
        step: (current: 2, total: 5),
      ),
      'delta': RepoUnreadable(delta, RepoTrouble.missing, ''),
    };

    inWindow('changed files with a current upstream show both zeros', (
      tester,
    ) async {
      final app = await openList(tester, {
        '': [atlas],
      }, FakeGlanceReader({
        'atlas': RepoSeen(
          atlas,
          branch: 'main',
          headSha: _sha,
          upstream: 'origin/main',
          changed: 1,
        ),
      }));
      expect(inRow('atlas', find.text('0')), findsNWidgets(2));
      expect(inRow('atlas', find.text('Nothing waiting')), findsNothing);
      await app.close();
    });

    inWindow('says what waits in each, as each answers', (tester) async {
      final reader = FakeGlanceReader(glances());
      final app = await openList(tester, list, reader);

      expect(order(app), ['atlas', 'beacon', 'compass', 'delta', 'ember']);
      expect(find.text('Clients'), findsOneWidget);
      expect(find.text('Reading, 4 of 5 done'), findsOneWidget);
      expect(inRow('atlas', find.text(r'D:\work\atlas')), findsOneWidget);
      expect(inRow('atlas', find.text('Nothing waiting')), findsOneWidget);
      expect(inRow('atlas', find.text('Not fetched yet')), findsOneWidget);
      expect(inRow('atlas', find.text('0')), findsNothing);
      for (final text in ['feature/lamp', '3', '2', '14']) {
        expect(inRow('beacon', find.text(text)), findsOneWidget, reason: text);
      }
      expect(
        inRow('compass', find.text('Detached at 4f1c2d9')),
        findsOneWidget,
      );
      expect(
        inRow('compass', find.text('Rebasing, step 2 of 5')),
        findsOneWidget,
      );
      expect(inRow('delta', find.text('The folder is gone')), findsOneWidget);
      for (final action in ['Find the folder…', 'Remove from the list']) {
        expect(inRow('delta', find.text(action)), findsOneWidget);
      }
      expect(inRow('ember', find.text('Reading…')), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          'beacon, feature/lamp, 3 files changed, 2 commits to push, '
          '14 commits to pull, Not fetched yet',
        ),
        findsOneWidget,
      );

      // Leaving stops the one that does not answer; coming back shows what
      // was known while it is read again.
      expect(reader.stopped, isEmpty);
      await app.press(LogicalKeyboardKey.digit4, control: true);
      expect(viewOf(app), MainView.activity);
      expect(reader.stopped, ['ember']);
      reader.asked.clear();
      reader.glances.remove('beacon');
      await app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
      expect(reader.asked, contains('beacon'));
      expect(inRow('beacon', find.text('14')), findsOneWidget);
      await app.close();
    });

    inWindow('can start with what has something to do', (tester) async {
      final app = await openList(tester, list, FakeGlanceReader(glances()));
      await tester.tap(find.text('To do first'));
      await app.settle();
      expect(order(app), ['beacon', 'compass', 'delta', 'atlas', 'ember']);
      expect(find.text('With something to do'), findsOneWidget);
      // For the session.
      await app.press(LogicalKeyboardKey.digit4, control: true);
      await app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
      expect(order(app).first, 'beacon');
      await app.close();
    });

    inWindow('its shortcut shows the row that has the keys', (tester) async {
      final app = await openList(tester, list, FakeGlanceReader(glances()));
      Future<void> press() =>
          app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
      expect(focusOf(app, 'atlas'), RowPart.row);

      // Opened otherwise, the page waits for a key.
      await app.press(LogicalKeyboardKey.digit4, control: true);
      expect(viewOf(app), MainView.activity);
      app.container.read(mainViewProvider.notifier).state =
          MainView.repositories;
      await app.settle();
      expect(focusOf(app, 'atlas'), isNull);
      await press();
      expect(focusOf(app, 'atlas'), RowPart.row);
      await app.press(LogicalKeyboardKey.arrowDown);
      await press();
      expect(focusOf(app, 'beacon'), RowPart.row);
      expect(focusOf(app, 'atlas'), isNull);
      await app.close();
    });

    inWindow('shows the row Enter opens when Tab comes to it', (tester) async {
      final app = await openList(tester, list, FakeGlanceReader(glances()));
      await app.press(LogicalKeyboardKey.digit4, control: true);
      app.container.read(mainViewProvider.notifier).state =
          MainView.repositories;
      await app.settle();
      expect(focusOf(app, 'atlas'), isNull);
      await app.press(LogicalKeyboardKey.tab);
      expect(focusOf(app, 'atlas'), isNull);
      await app.press(LogicalKeyboardKey.tab, shift: true);
      expect(focusOf(app, 'atlas'), RowPart.row);
      await app.press(LogicalKeyboardKey.arrowDown);
      expect(focusOf(app, 'beacon'), RowPart.row);
      await app.close();
    });

    inWindow('is one stop of Tab, with the arrows inside', (tester) async {
      final app = await openList(tester, list, FakeGlanceReader(glances()));
      bool inTable() =>
          FocusManager.instance.primaryFocus?.debugLabel == 'all repositories';
      expect(inTable(), isTrue);
      expect(focusOf(app, 'atlas'), RowPart.row);
      await app.press(LogicalKeyboardKey.arrowDown);
      expect(focusOf(app, 'beacon'), RowPart.row);
      await app.press(LogicalKeyboardKey.arrowRight);
      expect(focusOf(app, 'beacon'), RowPart.changes);
      await app.press(LogicalKeyboardKey.arrowLeft);
      expect(focusOf(app, 'beacon'), RowPart.row);
      await app.press(LogicalKeyboardKey.end);
      expect(focusOf(app, 'ember'), RowPart.row);
      await app.press(LogicalKeyboardKey.arrowDown);
      expect(focusOf(app, 'ember'), RowPart.row);
      await app.press(LogicalKeyboardKey.home);
      expect(focusOf(app, 'atlas'), RowPart.row);
      await app.press(LogicalKeyboardKey.tab);
      expect(inTable(), isFalse);
      await app.press(LogicalKeyboardKey.tab, shift: true);
      expect(inTable(), isTrue);
      await app.close();
    });

    inWindow('tells the path under the mouse once it moves, until a key', (
      tester,
    ) async {
      final app = await openList(tester, list, FakeGlanceReader(glances()));
      await app.press(LogicalKeyboardKey.digit4, control: true);
      // The mouse rests where the page puts a row.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(150, 190));
      Future<void> wait() async {
        await app.settle();
        await tester.pump(const Duration(seconds: 2));
      }

      await app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
      await wait();
      expect(
        tester.getRect(row('atlas')).contains(const Offset(150, 190)),
        isTrue,
      );
      final path = find.text(r'D:\work\atlas');
      expect(path, findsOneWidget);

      await mouse.moveBy(const Offset(4, 0));
      await wait();
      expect(path, findsNWidgets(2));
      await app.press(LogicalKeyboardKey.arrowDown);
      await wait();
      expect(path, findsOneWidget);
      expect(focusOf(app, 'beacon'), RowPart.row);
      await mouse.moveBy(const Offset(4, 0));
      await wait();
      expect(path, findsNWidgets(2));
      await mouse.removePointer();
      await app.close();
    });

    inWindow('reads again when the window comes back', (tester) async {
      final reader = FakeGlanceReader(
        {...glances(), 'ember': RepoSeen(ember, branch: 'main')},
      );
      final app = await openList(tester, list, reader);
      expect(find.text('5 repositories, 3 with something to do'), findsOne);
      reader.asked.clear();
      reader.glances['atlas'] = RepoSeen(atlas, branch: 'main', changed: 7);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await app.settle();
      expect(reader.asked, hasLength(5));
      expect(inRow('atlas', find.text('7')), findsOneWidget);

      reader.asked.clear();
      await app.press(LogicalKeyboardKey.keyR, control: true);
      expect(reader.asked, hasLength(5));
      await app.close();
    });
  });

  inWindow('sixty repositories are built as they scroll', (tester) async {
    final repos = [
      for (var i = 0; i < 60; i++) listedRepo('repo-${'$i'.padLeft(2, '0')}'),
    ];
    final app = await openList(
      tester,
      {'': repos},
      FakeGlanceReader({
        for (final repo in repos) repo.displayName: RepoSeen(repo),
      }),
    );
    expect(order(app).length, lessThan(30));
    await app.press(LogicalKeyboardKey.end);
    expect(row('repo-00'), findsNothing);
    expect(focusOf(app, 'repo-59'), RowPart.row);
    final list = tester.getRect(
      find.descendant(
        of: find.byType(RepositoriesPage),
        matching: find.byType(ListView),
      ),
    );
    expect(
      tester.getRect(row('repo-59')).bottom,
      lessThanOrEqualTo(list.bottom),
    );
    await app.press(LogicalKeyboardKey.home);
    expect(tester.getRect(row('repo-00')).top, list.top);
    await app.close();
  });

  inWindow('large text fits in the smallest window', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repo = listedRepo('meridian-observatory-instruments-and-charts');
    final app = await openList(
      tester,
      {
        'Clients of the observatory': [repo, listedRepo('gone')],
      },
      FakeGlanceReader({
        repo.displayName: RepoSeen(
          repo,
          branch: 'feature/a-branch-with-quite-a-long-name',
          headSha: _sha,
          upstream: 'origin/x',
          changed: 1284,
          ahead: 120,
          behind: 3411,
          operation: InProgressOp.rebase,
          step: (current: 12, total: 50),
        ),
        'gone': RepoUnreadable(listedRepo('gone'), RepoTrouble.notTrusted, ''),
      }),
      size: const Size(800, 500),
    );
    final path = find.textContaining(RegExp(r'^D:.*….*charts$'));
    expect(inRow(repo.displayName, path), findsOneWidget);
    // An overflow fails the test by itself.
    expect(inRow(repo.displayName, find.text('3411')), findsOneWidget);
    await app.close();
  });

  group('real repositories', () {
    late Directory root;

    void git(String repo, List<String> args) {
      final result = Process.runSync('git', [
        '-c', 'user.name=Ada', '-c', 'user.email=ada@meridian.dev', //
        '-c', 'commit.gpgsign=false', ...args,
      ], workingDirectory: '${root.path}/$repo');
      if (result.exitCode != 0) fail('$args: ${result.stderr}');
    }

    setUp(() {
      root = Directory.systemTemp.createTempSync('gitopen_all');
      for (final repo in ['server', 'one', 'two']) {
        Directory('${root.path}/$repo').createSync();
        git(repo, ['init', '-q', '-b', 'main']);
        File('${root.path}/$repo/a.txt').writeAsStringSync('a\n');
        git(repo, ['add', '-A']);
        git(repo, ['commit', '-q', '-m', 'Start $repo']);
      }
      git('one', ['remote', 'add', 'origin', '../server']);
      git('one', ['fetch', '-q']);
      git('one', ['reset', '-q', '--hard', 'origin/main']);
      git('one', ['branch', '-q', '-u', 'origin/main']);
      git('server', ['commit', '-q', '--allow-empty', '-m', 'Second step']);
      File('${root.path}/two/a.txt').writeAsStringSync('b\n');
    });
    tearDown(() {
      if (Platform.isWindows) {
        Process.runSync('attrib', ['-R', '${root.path}\\*', '/S', '/D']);
      }
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        stderr.writeln('repositories not removed: $e');
      }
    });

    RepoId? active(AppWindow app) =>
        app.container.read(activeWorkspaceIdProvider);
    RepoId idOf(AppWindow app, String name) => app.container
        .read(workspaceManagerProvider)
        .firstWhere((w) => w.location.displayName == name)
        .location
        .id;

    /// The window with "one" open, and "two" in the list.
    Future<AppWindow> openReal(WidgetTester tester) async {
      final app = await AppWindow.open(
        tester,
        size: const Size(1440, 900),
        theme: AppTheme.light,
        repoPath: '${root.path}/one',
      );
      await tester.runAsync(() async {
        await app.container
            .read(workspaceManagerProvider.notifier)
            .open('${root.path}/two');
        await app.container.read(repoOrganizerProvider.notifier).refresh();
      });
      await app.waitFor(find.text('Start server'));
      return app;
    }

    inWindow('a row opens its repository, its changes too', (tester) async {
      final app = await openReal(tester);
      // From the switcher, whose first line it is.
      await app.press(LogicalKeyboardKey.keyT, control: true);
      final entry = find.descendant(
        of: find.byType(RepoTreePopover),
        matching: find.text('All repositories'),
      );
      expect(
        tester.getTopLeft(entry).dy,
        lessThan(tester.getTopLeft(find.text('two')).dy),
      );
      await tester.tap(entry);
      await app.settle();
      expect(viewOf(app), MainView.repositories);
      expect(find.byType(RepoTreePopover), findsNothing);

      await app.waitFor(inRow('two', find.text('1')));
      await tester.tap(inRow('two', find.text('1')));
      await app.waitFor(find.textContaining('a.txt'));
      expect(active(app), idOf(app, 'two'));
      expect(viewOf(app), MainView.changes);

      await app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
      await app.waitFor(row('one'));
      await tester.tap(inRow('one', find.text('one')));
      await app.waitFor(find.text('Start server'));
      expect(active(app), idOf(app, 'one'));
      expect(viewOf(app), MainView.graph);
      await app.close();
    });

    inWindow('the numbers follow a fetch and a commit', (tester) async {
      final app = await openReal(tester);
      await app.press(LogicalKeyboardKey.keyT, control: true, shift: true);
      await app.waitFor(inRow('one', find.text('Nothing waiting')));
      await app.waitFor(inRow('two', find.text('No remote')));
      await tester.tap(find.text('Fetch all'));
      await app.waitFor(inRow('one', find.text('1')));
      await app.waitFor(inRow('two', find.text('No remote')));
      expect(find.text('Fetch all'), findsOneWidget);

      Finder says(String words) =>
          find.bySemanticsLabel(RegExp('^one, main, $words, Last fetch'));
      // What moves while a fetch reloads the views counts as part of it.
      final runner = app.container.read(actionRunnerProvider);
      final repos = app.container
          .read(workspaceManagerProvider)
          .map((workspace) => workspace.location);
      for (var i = 0; repos.any((r) => runner.activeRefresh(r) != null); i++) {
        expect(i, lessThan(60), reason: 'the refresh never ends');
        await app.waitFor(row('one'));
      }
      git('one', ['commit', '-q', '--allow-empty', '-m', 'Mine']);
      await app.waitFor(says('1 commit to push, 1 commit to pull'));

      File('${root.path}/one/new.txt').writeAsStringSync('n\n');
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await app.waitFor(
        says('1 file changed, 1 commit to push, 1 commit to pull'),
      );
      await app.close();
    });
  });
}
