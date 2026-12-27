// The real window over a real repository.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/recover/recover_view.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';

void main() {
  late Directory root;
  late String dir;
  late AppWindow app;

  String git(List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: dir);
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(' ')}: ${result.stderr}');
    }
    return (result.stdout as String).trim();
  }

  void commit(String path, String message) {
    File(p.join(dir, path)).writeAsStringSync('$message\n');
    git(['add', '-A']);
    git(['commit', '-qm', message]);
  }

  setUpAll(loadAppFonts);

  setUp(() {
    root = Directory.systemTemp.createTempSync('gitopen_demo');
    dir = p.join(root.path, 'tides');
    Directory(dir).createSync();
    git(['init', '-q', '-b', 'main']);
    git(['config', 'user.name', 'Ada Ferreira']);
    git(['config', 'user.email', 'ada@example.com']);
    git(['config', 'core.autocrlf', 'false']);
    git(['config', 'commit.gpgsign', 'false']);
    commit('tide.txt', 'First tide');
    git(['switch', '-qc', 'moon']);
    commit('moon.txt', 'Add the moon');
    git(['switch', '-q', 'main']);
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<void> until(
    WidgetTester tester,
    bool Function() done,
    String what,
  ) async {
    for (var i = 0; i < 400; i++) {
      if (done()) return app.settle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    throw TestFailure('Never happened: $what');
  }

  Future<void> open(WidgetTester tester) async {
    app = await AppWindow.open(
      tester,
      size: const Size(1200, 800),
      theme: AppTheme.light,
      repoPath: dir,
    );
  }

  final box = find.descendant(
    of: find.byType(CommitBox),
    matching: find.byType(EditableText),
  );
  String typed(WidgetTester tester) =>
      tester.widget<EditableText>(box).controller.text;

  testWidgets('the keys undo a commit, its message comes back, and redo', (
    tester,
  ) async {
    File(p.join(dir, 'tide.txt')).writeAsStringSync('Second tide\n');
    git(['add', '-A']);
    final before = git(['rev-parse', 'main']);
    await open(tester);
    app.container.read(mainViewProvider.notifier).state = MainView.changes;
    await app.waitFor(box);
    await tester.enterText(box, 'Second tide\n\nWith a body');
    await app.settle();
    await app.press(LogicalKeyboardKey.enter, control: true);
    await until(tester, () => git(['rev-parse', 'main']) != before, 'commit');
    final made = git(['rev-parse', 'main']);
    await app.waitFor(find.text('Commit "Second tide"'));
    final notice = tester.getCenter(find.text('Commit "Second tide"'));
    expect(tester.getRect(find.byType(StatusBar)).contains(notice), isTrue);
    for (final label in ['Undo', 'Git commands']) {
      expect(tester.getCenter(find.text(label)).dy, closeTo(notice.dy, 1));
    }

    // Left to the text field that has the focus.
    File(p.join(dir, 'tide.txt')).writeAsStringSync('Third tide\n');
    app.container.invalidate(gitReadOperationsProvider);
    await app.waitFor(box);
    await tester.enterText(box, 'draft');
    await app.press(LogicalKeyboardKey.keyZ, control: true);
    await app.waitFor(find.text('Commit "Second tide"'));
    expect(git(['rev-parse', 'main']), made);
    expect(find.text('Undo this action?'), findsNothing);

    // The field took its own typing back.
    await tester.enterText(box, 'draft');
    FocusManager.instance.primaryFocus!.unfocus();
    await app.settle();
    await app.press(LogicalKeyboardKey.keyZ, control: true);
    await until(tester, () => git(['rev-parse', 'main']) == before, 'undo');
    expect(git(['diff', '--cached', '--name-only']), 'tide.txt');
    await until(
      tester,
      () => typed(tester).startsWith('Second tide\n\nWith a body\n\n'),
      'the message in the box',
    );
    expect(typed(tester), endsWith('draft'));
    await app.waitFor(find.text('Undone: Commit "Second tide"'), brief: true);
    final bar = find.byType(StatusBar);
    expect(
      find.descendant(of: bar, matching: find.text('main')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.textContaining('1 file changed')),
      findsOneWidget,
    );

    await tester.enterText(box, 'Second tide\n\nWith a body');
    FocusManager.instance.primaryFocus!.unfocus();
    await app.settle();
    await app.press(LogicalKeyboardKey.keyZ, control: true, shift: true);
    await until(tester, () => git(['rev-parse', 'main']) == made, 'redo');
    await until(tester, () => typed(tester).isEmpty, 'the box is empty again');
    await app.close();
  });

  testWidgets('after a commit the keys undo what was typed since, then the '
      'commit', (tester) async {
    File(p.join(dir, 'tide.txt')).writeAsStringSync('Second tide\n');
    git(['add', '-A']);
    // Something is left after the commit, and the message stays with it.
    File(p.join(dir, 'later.txt')).writeAsStringSync('Later\n');
    final before = git(['rev-parse', 'main']);
    await open(tester);
    app.container.read(mainViewProvider.notifier).state = MainView.changes;
    await app.waitFor(box);
    for (final text in ['Second', 'Second tide']) {
      await tester.enterText(box, text);
      await tester.pump(const Duration(seconds: 1));
    }
    await app.press(LogicalKeyboardKey.enter, control: true);
    await until(tester, () => git(['rev-parse', 'main']) != before, 'commit');
    final made = git(['rev-parse', 'main']);
    await until(tester, () => typed(tester).isEmpty, 'the empty box');
    await until(
      tester,
      () => !app.container.read(busyProvider).isBusy,
      'the end of the refresh',
    );
    // The keys are back on the files: the person goes to the next message.
    await app.tap(box);
    await tester.pump(const Duration(seconds: 1));

    // Typed with the keyboard: enterText would take the focus again.
    tester.testTextInput.enterText('draft');
    await tester.pump(const Duration(milliseconds: 100));
    expect(typed(tester), 'draft');
    await app.press(LogicalKeyboardKey.keyZ, control: true);
    expect(typed(tester), isEmpty);
    await app.settle();
    expect(git(['rev-parse', 'main']), made);

    await app.press(LogicalKeyboardKey.keyZ, control: true);
    await until(tester, () => git(['rev-parse', 'main']) == before, 'undo');
    await until(tester, () => typed(tester) == 'Second tide', 'the message');
    await until(
      tester,
      () => !app.container.read(busyProvider).isBusy,
      'the end of the refresh',
    );

    await app.press(LogicalKeyboardKey.keyZ, control: true, shift: true);
    await until(tester, () => git(['rev-parse', 'main']) == made, 'redo');
    await until(tester, () => typed(tester).isEmpty, 'the empty box again');
    await app.close();
  });

  testWidgets('the undo of an earlier action is asked first', (tester) async {
    await open(tester);
    await app.waitFor(find.text('First tide'));
    final actions = app.container;
    Future<void> create(String name) async {
      final repo = actions.read(workspaceManagerProvider).single.location;
      unawaited(
        actions.read(gitActionsControllerProvider).createBranch(repo, name),
      );
      await app.waitFor(find.text('Create branch $name'), brief: true);
      await until(
        tester,
        () => !actions.read(busyProvider).isBusy,
        'the end of the refresh',
      );
    }

    await create('one');
    await create('two');
    await app.press(LogicalKeyboardKey.keyZ, control: true);
    await until(tester, () => !git(['branch']).contains('two'), 'undo of two');
    expect(git(['branch']), contains('one'));
    await until(
      tester,
      () => !actions.read(busyProvider).isBusy,
      'the end of the refresh',
    );
    await app.press(LogicalKeyboardKey.keyZ, control: true);
    await until(tester, () => !git(['branch']).contains('one'), 'undo of one');

    await create('three');
    git(['branch', '-D', 'three']);
    git(['branch', 'three', 'moon']);
    await app.press(LogicalKeyboardKey.keyZ, control: true);
    await app.waitFor(find.text('Recover to a new place…'));
    expect(find.textContaining('three'), findsWidgets);
    expect(git(['rev-parse', 'three']), git(['rev-parse', 'moon']));
    await app.close();
  });

  testWidgets('Activity lists the commands, and copies them', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await open(tester);
    await app.waitFor(find.text('First tide'));
    final repo = app.container.read(workspaceManagerProvider).single.location;
    unawaited(
      app.container
          .read(gitActionsControllerProvider)
          .createBranch(repo, 'neap'),
    );
    await app.waitFor(find.text('Git commands'), brief: true);
    await tester.tap(find.text('Git commands'));
    await app.waitFor(find.text('Copy all'));
    expect(find.textContaining('git branch'), findsOneWidget);
    await app.tap(find.text('Copy all'));
    expect(copied, 'git check-ref-format --branch neap\ngit branch -- neap');
    await app.close();
  });

  testWidgets('a deleted branch is found and brought back', (tester) async {
    final moon = git(['rev-parse', 'moon']);
    git(['switch', '-q', 'moon']);
    git(['switch', '-q', 'main']);
    git(['branch', '-qD', 'moon']);
    git(['branch', 'moon']);
    await open(tester);
    app.container.read(mainViewProvider.notifier).state = MainView.recover;
    await app.waitFor(find.text('Add the moon'));
    expect(find.byType(RecoverView), findsOneWidget);
    await app.tap(find.text('Bring it back here'));
    await until(
      tester,
      () => git(['branch']).split('\n').length == 3,
      'a new branch',
    );
    // The taken name gets a number, and the other branch stays.
    expect(git(['rev-parse', 'main']), git(['rev-parse', 'moon']));
    expect(git(['for-each-ref', '--points-at=$moon']), contains('recovered'));
    await app.waitFor(find.text('Nothing is lost'));
    await app.close();
  });
}
