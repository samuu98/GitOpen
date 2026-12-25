// The real window over two real repositories with the same name.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';

void main() {
  late Directory root;
  late AppWindow app;

  String git(String dir, List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: dir);
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(' ')}: ${result.stderr}');
    }
    return (result.stdout as String).trim();
  }

  String repoIn(String folder) {
    final dir = p.join(root.path, folder, 'tides');
    Directory(dir).createSync(recursive: true);
    git(dir, ['init', '-q', '-b', 'main']);
    git(dir, ['config', 'user.name', 'Ada Ferreira']);
    git(dir, ['config', 'user.email', 'ada@example.com']);
    git(dir, ['config', 'commit.gpgsign', 'false']);
    git(dir, ['commit', '-q', '--allow-empty', '-m', 'First tide in $folder']);
    return dir;
  }

  setUpAll(loadAppFonts);
  setUp(() {
    root = Directory.systemTemp.createTempSync('gitopen_demo');
  });
  tearDown(() => deleteWhenFree(root));

  Future<void> branch(RepoLocation repo, String name) async {
    unawaited(
      app.container.read(gitActionsControllerProvider).createBranch(repo, name),
    );
    await app.waitFor(find.text('Create branch $name'), brief: true);
    while (app.container.read(busyProvider).isBusy) {
      await app.waitFor(find.byType(Navigator));
    }
  }

  testWidgets('a row of another repository names it, and its undo asks', (
    tester,
  ) async {
    final north = repoIn('north');
    final south = repoIn('south');
    app = await AppWindow.open(
      tester,
      size: const Size(1200, 800),
      theme: AppTheme.light,
      repoPath: north,
    );
    await app.waitFor(find.text('First tide in north'));
    await branch(
      app.container.read(workspaceManagerProvider).single.location,
      'neap',
    );

    final other = (await tester.runAsync(
      () => app.container.read(workspaceManagerProvider.notifier).open(south),
    ))!;
    app.container.read(activeWorkspaceIdProvider.notifier).state =
        other.location.id;
    await app.waitFor(find.text('First tide in south'));
    await branch(other.location, 'spring');
    app.container.read(mainViewProvider.notifier).state = MainView.activity;
    await app.waitFor(find.text('Clear completed'));

    final named = find.textContaining(
      'tides, in ${p.join(root.path, 'north')}',
      findRichText: true,
    );
    expect(named, findsOneWidget);
    expect(
      find.textContaining('tides, in ${p.join(root.path, 'south')}'),
      findsNothing,
    );
    final undo = find.descendant(
      of: find.ancestor(of: named, matching: find.byType(InkWell)).first,
      matching: find.text('Undo'),
    );
    await app.tap(undo);
    await app.waitFor(find.text('Undo this action?'));
    expect(named, findsNWidgets(2));
    await app.tap(find.text('Cancel'));
    expect(git(north, ['branch']), contains('neap'));

    await app.tap(undo);
    await app.waitFor(find.text('Undo this action?'));
    await app.tap(find.text('Undo').last);
    for (var i = 0; i < 200 && git(north, ['branch']).contains('neap'); i++) {
      await app.waitFor(find.byType(Navigator), brief: true);
    }
    expect(git(north, ['branch']), isNot(contains('neap')));
    expect(git(south, ['branch']), contains('spring'));
    await app.close();
  });
}
