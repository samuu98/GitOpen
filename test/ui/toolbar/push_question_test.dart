import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/stack_repo.dart';

/// The tags, or the branches, that the server of [remote] has.
String _onServer(PreviewRepo repo, String remote, [String what = 'tag']) =>
    repo.git([
      '--git-dir=${repo.git(['config', 'remote.$remote.url'])}',
      what,
    ]);

void main() {
  setUpAll(loadWindowFonts);

  testWidgets('a first push adds a remote before asking what to send', (
    tester,
  ) async {
    final repo = StackRepo.create()..git(['switch', '-q', 'main']);
    addTearDown(repo.delete);
    final server = repo.git(['config', 'remote.origin.url']);
    repo.git(['remote', 'remove', 'origin']);
    final app = await AppWindow.open(
      tester,
      size: const Size(800, 600),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.tap(find.text('Push'));
    await app.waitFor(find.byType(AppDialog));
    expect(find.text('Add remote'), findsOneWidget);
    await app.tap(find.text('Cancel'));
    expect(repo.git(['remote']), isEmpty);

    await app.tap(find.byTooltip('More push options'));
    await app.tap(find.text('Push branch…'));
    await app.waitFor(find.text('Add remote'));
    final fields = find.descendant(
      of: find.byType(AppDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.first, 'upstream');
    await tester.enterText(fields.last, server);
    await app.tap(find.text('Add'));
    await app.waitFor(find.text('Push branch'));
    expect(repo.git(['remote']), 'upstream');
    await app.tap(find.text('Cancel'));
    await app.tap(find.text('Push'));
    await app.waitFor(find.text('Push to upstream?'));
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  testWidgets('Pull can choose a remote branch without setting an upstream', (
    tester,
  ) async {
    final repo = StackRepo.create()
      ..git(['switch', '-q', 'main'])
      ..git(['branch', '--unset-upstream']);
    addTearDown(repo.delete);
    final app = await AppWindow.open(
      tester,
      size: const Size(800, 600),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    try {
      await app.tap(find.text('Pull'));
      await app.waitFor(find.byType(AppDialog));
      final dialog = find.byType(AppDialog);
      Finder inside(String name) =>
          find.descendant(of: dialog, matching: find.text(name));
      expect(inside('origin/main'), findsOneWidget);
      await app.tap(inside('Choose branch'));
      await app.waitFor(find.text('Pull origin/main into main?'));
      await app.tap(find.text('Cancel'));
      expect(repo.git(['branch', '--format=%(upstream)', '--list', 'main']),
          isEmpty);
    } finally {
      await app.close();
    }
  });

  testWidgets('Pull and Fetch explain an absent remote', (tester) async {
    final repo = PreviewRepo.create(clash: false)
      ..git(['remote', 'remove', 'origin']);
    addTearDown(repo.delete);
    final app = await AppWindow.open(
      tester,
      size: const Size(1080, 700),
      theme: AppTheme.dark,
      repoPath: repo.path,
    );
    await app.tap(find.text('Pull'));
    await app.waitFor(find.textContaining(RegExp('no remote|Pull from')));
    expect(find.textContaining('no remote'), findsOneWidget);
    await app.tap(find.byTooltip('Fetch (F5) and ways to pull'));
    await app.tap(find.text('Fetch'));
    await app.waitFor(find.textContaining('Nothing to fetch'), brief: true);
    await app.close();
  });

  Future<AppWindow> ask(
    WidgetTester tester,
    PreviewRepo repo, {
    Duration? sinceFetch = Duration.zero,
  }) async {
    addTearDown(repo.delete);
    // Where a push goes is not always where the branches come from.
    repo.git([
      'config',
      'remote.origin.pushurl',
      'https://ada:hunter2@example.test/almanac.git',
    ]);
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
      overrides: [
        lastFetchProvider.overrideWith(
          (_, _) async => sinceFetch == null
              ? null
              : DateTime.now().subtract(sinceFetch),
        ),
      ],
    );
    final push = find.descendant(
      of: find.byType(GitToolbar),
      matching: find.textContaining('Push'),
    );
    // Twice, before git says where it goes: it is asked once.
    await tester.tap(push);
    await tester.tap(push);
    await app.waitFor(find.byType(ConfirmDialog));
    await app.settle();
    expect(find.text('Push to origin?'), findsOneWidget);
    expect(find.textContaining('example.test/almanac.git'), findsOneWidget);
    expect(find.textContaining('hunter2'), findsNothing);
    return app;
  }

  testWidgets('says how many commits of which branch go, and where', (
    tester,
  ) async {
    final repo = StackRepo.create()
      ..commit('Ada Lind', 'Warn twice', {'src/twice.ts': 'export {};\n'});
    final app = await ask(tester, repo);
    expect(
      find.textContaining('This sends 1 commit of "feature/alerts" to origin:'),
      findsOneWidget,
    );
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  testWidgets('dates the count on a branch the server had', (tester) async {
    final repo = StackRepo.create()
      ..commit('Ada Lind', 'Warn twice', {'src/twice.ts': 'export {};\n'});
    final app = await ask(tester, repo, sinceFetch: const Duration(hours: 2));
    expect(
      find.textContaining('counted from the last fetch, 2 h ago'),
      findsOne,
    );
    expect(find.textContaining('1 commit'), findsWidgets);
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  testWidgets('does not call a clone unknown', (tester) async {
    final repo = StackRepo.create()..git(['switch', '-qc', 'tides']);
    final app = await ask(tester, repo, sinceFetch: null);
    expect(find.textContaining('when this repository was cloned'), findsOne);
    expect(find.textContaining('never been fetched'), findsNothing);
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  testWidgets('says that the server gets a new branch', (tester) async {
    final repo = StackRepo.create()
      ..git(['switch', '-q', '-c', 'feature/tides'])
      ..commit('Ada Lind', 'Draw the tides', {'src/tides.ts': 'export {};\n'})
      ..commit('Ada Lind', 'Name the tides', {'src/names.ts': 'export {};\n'});
    final app = await ask(
      tester,
      repo,
      sinceFetch: const Duration(minutes: 28),
    );
    expect(
      find.textContaining(
        'origin did not have "feature/tides" at the last fetch, 28 min ago. '
        'This sends "feature/tides" with 2 commits:',
      ),
      findsOneWidget,
    );
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  Future<AppWindow> askTags(
    WidgetTester tester,
    PreviewRepo repo, {
    String remote = 'origin',
  }) async {
    addTearDown(repo.delete);
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.waitFor(find.byType(GitToolbar));
    await app.tap(find.byTooltip('More push options'));
    await app.tap(find.text('Push tags'));
    await app.waitFor(find.byType(ConfirmDialog));
    await app.settle();
    expect(find.text('Push tags to $remote?'), findsOneWidget);
    return app;
  }

  /// Says yes, and waits: what comes after the push reads the repository again.
  Future<void> sendTags(AppWindow app, {required bool Function() until}) async {
    await app.tap(find.widgetWithText(AppButton, 'Push tags'));
    await app.waitFor(find.byType(GitToolbar));
    bool isPushing() => app.container.read(busyProvider).isBusy || !until();
    for (var left = 400; left > 0 && isPushing(); left--) {
      await app.tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await app.tester.pump(const Duration(milliseconds: 20));
    }
    expect(app.container.read(busyProvider).isBusy, isFalse);
  }

  for (final (name, follow) in [
    ('without an upstream', <String>[]),
    ('that follows a local one', ['branch', '-q', '--set-upstream-to=main']),
  ]) {
    testWidgets('tags of a branch $name go alone to the only remote', (
      tester,
    ) async {
      final repo = StackRepo.create()
        ..git(['remote', 'rename', 'origin', 'upstream'])
        ..git(['switch', '-q', '--no-track', '-c', 'feature/tides', 'main'])
        ..git(['tag', 'try-out']);
      if (follow.isNotEmpty) repo.git(follow);
      final branches = _onServer(repo, 'upstream', 'branch');
      final app = await askTags(tester, repo, remote: 'upstream');
      expect(
        find.textContaining('that upstream does not have'),
        findsOneWidget,
      );
      await sendTags(app, until: () => _onServer(repo, 'upstream') != '');
      expect(_onServer(repo, 'upstream'), 'try-out\nv2.4.0');
      expect(_onServer(repo, 'upstream', 'branch'), branches);
      await app.close();
    });
  }

  testWidgets('tags are asked about too, with those the server lacks', (
    tester,
  ) async {
    final repo = StackRepo.create()
      ..git(['push', '-q', 'origin', 'v2.4.0'])
      ..git(['tag', 'try-out'])
      ..git(['tag', '-a', '-m', 'Next', 'v3.0.0']);
    final app = await askTags(tester, repo);
    String onServer() => _onServer(repo, 'origin');
    expect(
      find.textContaining('sends 2 tags that origin does not have:\n'),
      findsOneWidget,
    );
    expect(find.textContaining('try-out\nv3.0.0'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ConfirmDialog),
        matching: find.textContaining('v2.4.0'),
      ),
      findsNothing,
    );
    expect(find.textContaining('server.git'), findsOneWidget);
    await app.tap(find.text('Cancel'));
    expect(onServer(), 'v2.4.0');

    await app.tap(find.byTooltip('More push options'));
    await app.tap(find.text('Push tags'));
    await app.waitFor(find.byType(ConfirmDialog));
    await sendTags(app, until: () => onServer() != 'v2.4.0');
    expect(onServer(), 'try-out\nv2.4.0\nv3.0.0');
    await app.close();
  });

  testWidgets('a server that does not answer is said, with the local tags', (
    tester,
  ) async {
    final repo = StackRepo.create()
      ..git(['tag', 'try-out'])
      ..git(['config', 'remote.origin.pushurl', 'nowhere/server.git']);
    final app = await askTags(tester, repo);
    expect(
      find.textContaining('could not be asked which tags it has'),
      findsOneWidget,
    );
    expect(find.textContaining('try-out\nv2.4.0'), findsOneWidget);
    expect(find.textContaining('nowhere/server.git'), findsOneWidget);
    await app.tap(find.text('Cancel'));
    await app.close();
  });
}
