// Full-window screenshots of the real app over a real demo repository, written
// to build/pipeline/window/. Windows fonts are required, so it skips on CI.
//
//   flutter test test/ui/app_window_gallery_test.dart --concurrency=1
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/file_list_mode_toggle.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
import 'package:gitopen/ui/shell/closing.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';

import '../_helpers/app_window.dart';
import '../_helpers/demo_repo.dart';
import '../_helpers/screenshot.dart';

enum _Fixture {
  working,
  github,
  conflicted,
  mockup,
  pushed,
  detached,
  rebasing,
  longNames,
  none,
}

const _sizes = [
  Size(1000, 700),
  Size(1180, 760),
  Size(1440, 900),
  Size(2200, 1200),
];

class _Updater extends GitHubReleaseUpdater {
  static const _installer = ReleaseAsset(
    name: 'GitOpen-Setup-9.9.9.exe',
    downloadUrl: 'x',
    sizeBytes: 1,
    sha256: 'ab',
  );

  @override
  Future<AppRelease?> checkForUpdate(String currentVersion) async =>
      const AppRelease(version: '9.9.9', assets: [_installer]);

  @override
  ReleaseAsset? installerAssetFor(AppRelease release) => _installer;

  @override
  Future<void> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
  }) async {}
}

/// The commit the scenes select: it changes several files.
const _commit = 'Debounce the dashboard refresh';

Future<void> _selectCommit(AppWindow app) async {
  await app.tap(find.text(_commit));
  await app.waitFor(find.byTooltip('Copy full SHA'));
}

Future<void> _graph(AppWindow app, DemoRepo? repo) => _selectCommit(app);

Future<void> _graphCompact(AppWindow app, DemoRepo? repo) async {
  await app.container
      .read(appSettingsProvider.notifier)
      .setGraphDensity(GraphDensity.compact);
  await _selectCommit(app);
}

Future<void> _graphFiles(AppWindow app, DemoRepo? repo) async {
  await _selectCommit(app);
  await app.tap(find.byTooltip('All files'));
  await app.waitFor(find.byType(FileListModeToggle));
}

Future<void> _graphSplit(AppWindow app, DemoRepo? repo) async {
  app.container.read(diffViewModeProvider.notifier).state =
      DiffViewMode.sideBySide;
  await _selectCommit(app);
}

Future<void> _changes(AppWindow app, DemoRepo? repo) async {
  await app.waitFor(find.text(_commit));
  app.container.read(mainViewProvider.notifier).state = MainView.changes;
  await app.waitFor(find.textContaining('STALE_AFTER_MINUTES'));
}

Future<void> _conflict(AppWindow app, DemoRepo? repo) =>
    app.waitFor(find.textContaining('windGust'));

/// Loads the graph first: the drawer covers its left side.
Future<void> _drawer(AppWindow app, DemoRepo? repo) async {
  await _shown(app, repo);
  await app.press(LogicalKeyboardKey.keyB, control: true);
  await app.waitFor(find.textContaining('Local branches'));
}

Future<void> _pinnedDrawer(AppWindow app, DemoRepo? repo) async {
  await _drawer(app, repo);
  await app.tap(find.byTooltip('Keep open beside the content'));
  final stashes = find.textContaining('Stashes');
  if (stashes.evaluate().isEmpty) {
    await app.tester.drag(
      find.descendant(
        of: find.byType(Sidebar),
        matching: find.byType(CustomScrollView),
      ),
      const Offset(0, -250),
    );
    await app.settle();
  }
  await app.tap(stashes);
}

Future<void> _railFocus(AppWindow app, DemoRepo? repo) async {
  await _shown(app, repo);
  while (!app.hasFocus(LineIcons.history)) {
    await app.press(LogicalKeyboardKey.tab);
  }
  await app.press(LogicalKeyboardKey.arrowDown);
}

/// History, with nothing selected.
Future<void> _shown(AppWindow app, DemoRepo? repo) =>
    app.waitFor(find.byType(GraphMap));

Future<void> _mockup(AppWindow app, DemoRepo? repo) async {
  await app.waitFor(find.bySemanticsLabel('Stashes, 2 saved'));
  await app.tap(find.text('Draw the wind rose from hourly averages'));
  await app.waitFor(find.byTooltip('Copy full SHA'));
}

Future<void> _rebasing(AppWindow app, DemoRepo? repo) =>
    app.waitFor(find.textContaining('Rebasing, step'));

Future<void> _activity(AppWindow app, DemoRepo? repo) async {
  final ops = app.container.read(operationsProvider.notifier);
  final fetch = ops.start(OpKind.fetch, 'Fetch origin');
  ops.finishFailure(fetch, 'Could not resolve host: github.com');
  app.container.read(mainViewProvider.notifier).state = MainView.activity;
  await app.waitFor(find.text('Clear completed'));
}

Future<void> _branchMenu(AppWindow app, String branch, String item) async {
  await _drawer(app, null);
  await app.rightClick(find.text(branch));
  await app.tap(find.text('More'));
  await app.tap(find.text(item));
}

Future<void> _interactiveRebase(AppWindow app, DemoRepo? repo) async {
  final commit = find.text('Add a high-contrast theme');
  await app.waitFor(find.text(_commit));
  if (commit.evaluate().isEmpty) {
    await app.tester.drag(find.text(_commit), const Offset(0, -250));
  }
  await app.tester.ensureVisible(commit);
  await app.settle();
  await app.rightClick(commit);
  await app.tap(find.text('More'));
  await app.tap(find.text('Interactive rebase from here…'));
  await app.waitFor(find.text('Interactive rebase'));
}

Future<void> _commandPalette(AppWindow app, DemoRepo? repo) async {
  await app.waitFor(find.text(_commit));
  await app.press(LogicalKeyboardKey.keyP, control: true);
  await app.waitFor(find.byType(Dialog));
}

Future<void> _deleteBranch(AppWindow app, DemoRepo? repo) async {
  await _branchMenu(app, 'offline-cache', 'Delete…');
  await app.waitFor(find.textContaining('Delete branch'));
}

Future<void> _settings(AppWindow app, DemoRepo? repo) async {
  await app.waitFor(find.text(_commit));
  app.container.read(settingsOpenProvider.notifier).state = true;
  await app.waitFor(find.text('General'));
}

/// A newer release, as the startup check finds it.
Future<void> _update(AppWindow app, DemoRepo? repo) async {
  await app.tester.runAsync(() => checkForUpdatesAtStartup(app.container));
  await _settings(app, repo);
  await app.tap(find.text('Updates'));
  await app.waitFor(find.text('Release page'));
}

/// An update whose restart was called off.
Future<void> _updateLater(AppWindow app, DemoRepo? repo) async {
  await _update(app, repo);
  await app.container.read(updateControllerProvider.notifier).install();
  app.container.read(closingProvider.notifier).keepOpen();
  await app.waitFor(find.textContaining('when you close GitOpen'));
}

Future<void> _closing(AppWindow app, DemoRepo? repo) async {
  await app.waitFor(find.text(_commit));
  final location = app.container.read(workspaceManagerProvider).single.location;
  app.container.read(operationsProvider.notifier)
    ..start(OpKind.push, 'Pushing main to origin', repo: location)
    ..start(OpKind.clone, 'Cloning https://example.com/tide-tables.git');
  app.container.read(closingProvider.notifier).mayClose();
  // The work under the question goes on, with its indicators.
  await app.waitFor(find.byType(AppDialog), brief: true);
  await app.settle();
}

Future<void> _welcome(AppWindow app, DemoRepo? repo) async {
  await app.waitFor(find.byType(GitOpenApp));
}

Future<void> _fileHistory(AppWindow app, DemoRepo? repo) async {
  await app.container
      .read(appSettingsProvider.notifier)
      .setOpenedCommitHeight(560);
  await _graphFiles(app, repo);
  await app.rightClick(find.text('CHANGELOG.md'));
  await app.tap(find.text('File history'));
  await app.waitFor(find.byType(VersionRuler));
}

Future<void> _githubSignedOut(AppWindow app, DemoRepo? repo) async {
  app.container.read(mainViewProvider.notifier).state = MainView.github;
  await app.waitFor(find.textContaining('Sign in'));
}

void main() {
  final skip = !windowFontsAvailable;
  final repos = <_Fixture, DemoRepo>{};

  setUpAll(() async {
    if (skip) return;
    await loadWindowFonts();
  });
  tearDownAll(() {
    for (final repo in repos.values) {
      repo.dispose();
    }
  });

  DemoRepo? repoFor(_Fixture fixture) {
    if (fixture == _Fixture.none) return null;
    return repos[fixture] ??= switch (fixture) {
      // Its own repository: repointing origin would show in the other scenes.
      _Fixture.github => DemoRepo.create()..useGitHubOrigin(),
      _Fixture.mockup => DemoRepo.asInTheMockup(),
      // Building one takes long, so these change the one of the scenes above.
      _Fixture.pushed => repoFor(_Fixture.working)!..pushEverything(),
      _Fixture.detached => repoFor(_Fixture.working)!..detachHead(),
      _Fixture.longNames =>
        repoFor(_Fixture.working)!..continueAs(
          name: 'meridian-weather-station-dashboard-monorepo',
          branch:
              'feature/draw-the-wind-rose-from-hourly-averages-of-every-station',
        ),
      _Fixture.rebasing => repoFor(_Fixture.conflicted)!..rebaseInstead(),
      _ => DemoRepo.create(conflicted: fixture == _Fixture.conflicted),
    };
  }

  final scenes =
      <
        (
          String,
          Future<void> Function(AppWindow app, DemoRepo? repo),
          _Fixture,
        )
      >[
        ('graph', _graph, _Fixture.working),
        ('graph_compact', _graphCompact, _Fixture.working),
        ('graph_files', _graphFiles, _Fixture.working),
        ('graph_split', _graphSplit, _Fixture.working),
        ('changes', _changes, _Fixture.working),
        ('conflict', _conflict, _Fixture.conflicted),
        ('interactive_rebase', _interactiveRebase, _Fixture.working),
        ('command_palette', _commandPalette, _Fixture.working),
        ('delete_branch', _deleteBranch, _Fixture.working),
        ('settings', _settings, _Fixture.working),
        ('update', _update, _Fixture.working),
        ('update_later', _updateLater, _Fixture.working),
        ('closing', _closing, _Fixture.working),
        ('welcome', _welcome, _Fixture.none),
        ('file_history', _fileHistory, _Fixture.working),
        ('github_signed_out', _githubSignedOut, _Fixture.github),
        ('mockup', _mockup, _Fixture.mockup),
        ('drawer', _drawer, _Fixture.working),
        ('drawer_pinned', _pinnedDrawer, _Fixture.working),
        ('rail_focus', _railFocus, _Fixture.working),
        ('activity', _activity, _Fixture.working),
        ('nothing_to_push', _shown, _Fixture.pushed),
        ('detached', _shown, _Fixture.detached),
        ('rebasing', _rebasing, _Fixture.rebasing),
        ('long_names', _shown, _Fixture.longNames),
      ];

  // The frame with larger text too, from the smallest window on.
  const largeText = {
    'graph',
    'mockup',
    'drawer',
    'drawer_pinned',
    'rebasing',
    'long_names',
    'update',
    'update_later',
    'closing',
  };

  for (final (name, scene, fixture) in scenes) {
    for (final (size, textScale) in [
      for (final size in _sizes) (size, 1.0),
      if (largeText.contains(name)) ...const [
        (Size(800, 500), 1.3),
        (Size(1280, 800), 1.3),
      ],
    ]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final shot =
            '${name}_${theme.name}_${size.width.toInt()}'
            '${textScale == 1 ? '' : '_large_text'}';
        testWidgets(
          shot,
          (tester) async {
            final previousComparator = goldenFileComparator;
            goldenFileComparator = PipelineScreenshotComparator('window');
            debugDefaultTargetPlatformOverride = TargetPlatform.windows;
            // Tests paint shadows as solid bands otherwise.
            debugDisableShadows = false;
            // Overflows are reported in the log and stay visible in the PNG.
            final previousOnError = FlutterError.onError;
            FlutterError.onError = (details) {
              final message = details.exceptionAsString();
              if (message.contains('overflowed by')) {
                debugPrint('OVERFLOW $shot: $message');
              } else {
                previousOnError?.call(details);
              }
            };
            try {
              final repo = repoFor(fixture);
              tester.platformDispatcher.textScaleFactorTestValue = textScale;
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              final app = await AppWindow.open(
                tester,
                size: size,
                theme: theme,
                repoPath: repo?.path,
                updater: name.startsWith('update') ? _Updater() : null,
              );
              await scene(app, repo);
              await app.applySystemFonts();
              await expectLater(
                find.byType(GitOpenApp),
                matchesGoldenFile('$shot.png'),
              );
              await app.close();
            } finally {
              FlutterError.onError = previousOnError;
              debugDefaultTargetPlatformOverride = null;
              debugDisableShadows = true;
              goldenFileComparator = previousComparator;
            }
          },
          skip: skip,
          timeout: const Timeout(Duration(minutes: 5)),
        );
      }
    }
  }
}
