@TestOn('windows')
library;

// Screenshots of the page of all the repositories, over invented ones,
// written to build/pipeline/repositories/. Windows fonts are required, so it
// skips on CI.
//
//   flutter test test/ui/repositories/repositories_gallery_test.dart
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/repositories/fetch_all.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/repo_list.dart';
import '../../_helpers/screenshot.dart';

const _clients = r'D:\work\clients';

final _sha = CommitSha('4f1c2d9e8b7a6c5d4e3f2a1b0c9d8e7f6a5b4c3d');

/// By folder: what each says, from its location and its last fetch.
Map<String, List<RepoGlance>> _twelve() {
  final now = DateTime.now();
  RepoSeen seen(
    String name, {
    String folder = r'D:\work',
    String? branch = 'main',
    String? upstream = 'origin/main',
    bool gone = false,
    int changed = 0,
    int ahead = 0,
    int behind = 0,
    Duration? fetched = const Duration(hours: 3),
    InProgressOp operation = InProgressOp.none,
    ({int current, int total})? step,
    bool commits = true,
  }) => RepoSeen(
    listedRepo(name, folder: folder),
    branch: branch,
    headSha: commits ? _sha : null,
    isDetached: branch == null,
    upstream: upstream,
    isUpstreamGone: gone,
    changed: changed,
    ahead: ahead,
    behind: behind,
    lastFetch: fetched == null ? null : now.subtract(fetched),
    operation: operation,
    step: step,
  );
  return {
    '': [
      seen('meridian', changed: 4, ahead: 2),
      seen('wind-rose', branch: 'feature/hourly-averages', behind: 12),
      seen('almanac', fetched: const Duration(minutes: 4)),
    ],
    'Clients': [
      seen(
        'harbour-lights',
        folder: _clients,
        branch: 'release/2026.12',
        changed: 128,
        ahead: 14,
        behind: 3,
        fetched: const Duration(days: 9),
      ),
      seen(
        'tide-tables',
        folder: _clients,
        branch: null,
        upstream: null,
        changed: 2,
        operation: InProgressOp.rebase,
        step: (current: 2, total: 5),
      ),
      RepoUnreadable(
        listedRepo('old-lighthouse', folder: _clients),
        RepoTrouble.missing,
        '',
      ),
      seen('beacon-api', folder: _clients),
      seen('beacon-web', folder: _clients, fetched: const Duration(days: 40)),
    ],
    'Experiments': [
      seen('sextant', upstream: null, fetched: null),
      seen('kelvin', branch: 'try/new-parser', gone: true),
      seen('sketchbook', upstream: null, commits: false, fetched: null),
      RepoUnreadable(listedRepo('archive'), RepoTrouble.slow, ''),
    ],
  };
}

Map<String, List<RepoGlance>> _sixty() {
  const first = ['harbour', 'tide', 'beacon', 'sextant', 'compass', 'almanac'];
  const second = ['api', 'web', 'charts', 'mobile', 'tools', 'docs'];
  final now = DateTime.now();
  RepoGlance at(int i) => RepoSeen(
    listedRepo(
      '${first[i % 6]}-${second[i ~/ 6 % 6]}${i < 36 ? '' : '-next'}',
      folder: i < 20 ? r'D:\work' : _clients,
    ),
    branch: i % 7 == 3 ? 'feature/part-$i' : 'main',
    headSha: _sha,
    upstream: 'origin/main',
    changed: i % 5 == 1 ? i : 0,
    ahead: i % 8 == 2 ? i ~/ 4 + 1 : 0,
    behind: i % 9 == 4 ? i * 2 : 0,
    lastFetch: now.subtract(Duration(hours: i * 5 + 1)),
  );
  return {
    '': [for (var i = 0; i < 20; i++) at(i)],
    'Clients': [for (var i = 20; i < 60; i++) at(i)],
  };
}

class _Fetching extends FetchAll {
  @override
  FetchAllState build() => FetchAllState(
    rows: {
      const RepoId('meridian'): const FetchRunning('Receiving objects', 0.42),
      const RepoId('wind-rose'): const FetchFailed(
        'Could not resolve host: git.meridian.dev',
        '',
      ),
      const RepoId('harbour-lights'): const FetchFailed('Sign in needed', ''),
      const RepoId('tide-tables'): const FetchRunning(),
      const RepoId('beacon-api'): const FetchWaiting(),
      const RepoId('beacon-web'): const FetchWaiting(),
      const RepoId('sextant'): const FetchWithoutRemote(),
    },
    total: 10,
    done: 4,
  );
}

Future<void> _nothing(AppWindow app) async {}

Future<void> _toDoFirst(AppWindow app) async {
  await app.tester.tap(find.text('To do first'));
  await app.press(LogicalKeyboardKey.tab);
  for (var i = 0; !_inTable && i < 30; i++) {
    await app.press(LogicalKeyboardKey.tab);
  }
  await app.press(LogicalKeyboardKey.arrowDown);
  await app.press(LogicalKeyboardKey.arrowRight);
}

bool get _inTable =>
    FocusManager.instance.primaryFocus?.debugLabel == 'all repositories';

Future<void> _switcher(AppWindow app) =>
    app.press(LogicalKeyboardKey.keyT, control: true);

void main() {
  final skip = !windowFontsAvailable;

  setUpAll(() async {
    if (!skip) await loadWindowFonts();
  });

  const sizes = [Size(1000, 700), Size(1440, 900), Size(2200, 1300)];
  const small = Size(800, 500);
  final one = {
    '': [_twelve()['']!.first],
  };
  for (final (name, list, fetching, act, at) in [
    ('one', one, false, _nothing, sizes),
    ('twelve', _twelve(), false, _nothing, sizes),
    ('sixty', _sixty(), false, _nothing, sizes),
    ('fetching', _twelve(), true, _nothing, [...sizes, small]),
    ('to_do_first', _twelve(), false, _toDoFirst, [sizes[1]]),
    ('switcher', _twelve(), false, _switcher, [sizes[0]]),
    ('empty', <String, List<RepoGlance>>{}, false, _nothing, [sizes[0]]),
  ]) {
    for (final size in at) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final shot = '${name}_${theme.name}_${size.width.toInt()}';
        testWidgets(shot, skip: skip, (tester) async {
          final previousComparator = goldenFileComparator;
          goldenFileComparator = PipelineScreenshotComparator('repositories');
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          // Tests paint shadows as solid bands otherwise.
          debugDisableShadows = false;
          tester.platformDispatcher.textScaleFactorTestValue = size == small
              ? 1.3
              : 1;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          try {
            final app = await AppWindow.open(
              tester,
              size: size,
              theme: theme,
              overrides: [
                repoTreeStoreProvider.overrideWithValue(
                  FakeRepoList({
                    for (final MapEntry(:key, :value) in list.entries)
                      key: <RepoLocation>[for (final it in value) it.repo],
                  }),
                ),
                repoGlanceReaderProvider.overrideWithValue(
                  FakeGlanceReader({
                    for (final glance in list.values.expand((it) => it))
                      glance.repo.displayName: glance,
                  }),
                ),
                if (fetching) fetchAllProvider.overrideWith(_Fetching.new),
              ],
            );
            await tester.runAsync(
              () =>
                  app.container.read(repoOrganizerProvider.notifier).refresh(),
            );
            await app.settle();
            await app.press(
              LogicalKeyboardKey.keyT,
              control: true,
              shift: true,
            );
            await act(app);
            await app.settle();
            await app.applySystemFonts();
            await expectLater(
              find.byType(GitOpenApp),
              matchesGoldenFile('$shot.png'),
            );
            await app.close();
          } finally {
            debugDefaultTargetPlatformOverride = null;
            debugDisableShadows = true;
            goldenFileComparator = previousComparator;
          }
        });
      }
    }
  }
}
