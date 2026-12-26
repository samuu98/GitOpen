// Screenshots of the undo and of the lost work over the real window, written
// to build/pipeline/recover/. Windows fonts are required, so it skips on CI.
//
//   flutter test test/ui/recover/recover_gallery_test.dart --concurrency=1
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/demo_repo.dart';
import '../../_helpers/screenshot.dart';

String _git(DemoRepo repo, List<String> args) {
  final result = Process.runSync('git', args, workingDirectory: repo.path);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')}: ${result.stderr}');
  }
  return (result.stdout as String).trim();
}

RepoLocation _open(AppWindow app) =>
    app.container.read(workspaceManagerProvider).single.location;

Future<void> _until(AppWindow app, bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await app.tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await app.tester.pump(const Duration(milliseconds: 20));
  }
  await app.settle();
}

Future<void> _branch(AppWindow app, String name) async {
  unawaited(
    app.container
        .read(gitActionsControllerProvider)
        .createBranch(_open(app), name),
  );
  await app.waitFor(find.text('Create branch $name'), brief: true);
  await _until(app, () => !app.container.read(busyProvider).isBusy);
}

/// Work lost in each of the ways the view knows.
void _lose(DemoRepo repo) {
  _git(repo, ['stash', 'push', '-q', '-u', '-m', 'half a legend for the map']);
  _git(repo, ['stash', 'drop', '-q']);
  _git(repo, ['switch', '-q', '-c', 'spike/tide-tables']);
  for (final (file, message) in [
    ('src/tides/table.ts', 'Read the tide tables of the harbour'),
    ('src/tides/chart.ts', 'Draw high and low water on the chart'),
  ]) {
    File('${repo.path}/$file')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('$message\n');
    _git(repo, ['add', '-A']);
    _git(repo, ['commit', '-q', '-m', message]);
  }
  _git(repo, ['switch', '-q', 'develop']);
  _git(repo, ['branch', '-q', '-D', 'spike/tide-tables']);
  File('${repo.path}/README.md').writeAsStringSync('# Meridian, again\n');
  _git(repo, ['commit', '-qam', 'Rewrite the first page']);
  _git(repo, ['reset', '-q', '--hard', 'HEAD~1']);
}

final Map<String, Future<void> Function(AppWindow app, DemoRepo repo)> _scenes =
    {
      'recover': (app, repo) async {
        app.container.read(mainViewProvider.notifier).state = MainView.recover;
        await app.waitFor(find.text('Search again'));
        await app.tap(find.text('spike/tide-tables'));
      },
      'recover-empty': (app, repo) async {
        app.container.read(mainViewProvider.notifier).state = MainView.recover;
        await app.waitFor(find.text('Nothing is lost'));
      },
      'toast': (app, repo) async {
        await app.waitFor(find.textContaining('develop'));
        await _branch(app, 'feature/tide-tables');
      },
      'activity': (app, repo) async {
        await app.waitFor(find.textContaining('develop'));
        await _branch(app, 'feature/tide-tables');
        await _branch(app, "feature/lucia's");
        await app.press(LogicalKeyboardKey.keyZ, control: true);
        await _until(app, () => !_git(repo, ['branch']).contains('lucia'));
        await _until(app, () => !app.container.read(busyProvider).isBusy);
        await app.press(LogicalKeyboardKey.digit4, control: true);
        await app.tap(find.text("Create branch feature/lucia's"));
      },
      'refused': (app, repo) async {
        await app.waitFor(find.textContaining('develop'));
        await _branch(app, 'feature/tide-tables');
        _git(repo, ['branch', '-f', 'feature/tide-tables', 'main']);
        await app.press(LogicalKeyboardKey.keyZ, control: true);
        await app.waitFor(find.text('Recover to a new place…'));
      },
      'asked': (app, repo) async {
        await app.waitFor(find.textContaining('develop'));
        await _branch(app, 'feature/tide-tables');
        _git(repo, ['push', '-q', 'origin', 'feature/tide-tables']);
        _git(repo, ['push', '-q', 'origin', 'feature/tide-tables']);
        await app.press(LogicalKeyboardKey.keyZ, control: true);
        await app.waitFor(find.text('Undo on this computer only'));
      },
      'conflict': (app, repo) async {
        await app.waitFor(find.textContaining('feature/wind-rose'));
        unawaited(
          app.container
              .read(gitActionsControllerProvider)
              .merge(_open(app), 'main', MergeStrategy.defaultStrategy),
        );
        await app.waitFor(
          find.textContaining('A safety copy of both branches'),
        );
        await app.tap(find.byTooltip('Dismiss'));
      },
      'keys': (app, repo) async {
        app.container.read(settingsOpenProvider.notifier).state = true;
        await app.waitFor(find.text('Keybindings'));
        await app.tap(find.text('Keybindings'));
        await app.waitFor(find.text('Undo Last Action'));
      },
    };

void main() {
  setUpAll(() async {
    if (windowFontsAvailable) await loadWindowFonts();
  });

  for (final MapEntry(key: name, value: scene) in _scenes.entries) {
    testWidgets(
      name,
      (tester) async {
        final repo = name == 'conflict'
            ? DemoRepo.inConflict()
            : DemoRepo.create();
        addTearDown(repo.dispose);
        if (name == 'conflict') _git(repo, ['merge', '--abort']);
        if (name == 'recover') _lose(repo);
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        debugDisableShadows = false;
        final previous = goldenFileComparator;
        goldenFileComparator = PipelineScreenshotComparator('recover');
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        try {
          final app = await AppWindow.open(
            tester,
            size: const Size(1000, 720),
            theme: AppTheme.light,
            repoPath: repo.path,
          );
          await scene(app, repo);
          for (final theme in [AppTheme.light, AppTheme.dark]) {
            await tester.runAsync(
              () => app.container
                  .read(appSettingsProvider.notifier)
                  .setTheme(theme),
            );
            for (final (size, textScale) in const [
              (Size(1000, 720), 1.0),
              (Size(1440, 900), 1.0),
              (Size(800, 500), 1.3),
            ]) {
              tester.view.physicalSize = size * tester.view.devicePixelRatio;
              tester.platformDispatcher.textScaleFactorTestValue = textScale;
              for (var i = 0; i < 10; i++) {
                await tester.pump(const Duration(milliseconds: 50));
              }
              await app.applySystemFonts();
              await expectLater(
                find.byType(GitOpenApp),
                matchesGoldenFile(
                  '$name-${size.width.round()}-${theme.name}'
                  '${textScale == 1 ? '' : '-large-text'}.png',
                ),
              );
            }
          }
          await app.close();
        } finally {
          debugDefaultTargetPlatformOverride = null;
          debugDisableShadows = true;
          goldenFileComparator = previous;
        }
      },
      skip: !windowFontsAvailable,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
