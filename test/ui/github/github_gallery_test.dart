@TestOn('windows')
library;

// Full-window screenshots of the pull request and Actions pages, over invented
// data, written to build/pipeline/github/. Windows fonts are required, so it
// skips on CI.
//
//   flutter test test/ui/github/github_gallery_test.dart --concurrency=1
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/github/github_panel.dart';
import 'package:gitopen/ui/github/review_diff.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/demo_repo.dart';
import '../../_helpers/fake_review_api.dart';
import '../../_helpers/screenshot.dart';

const _title = 'Read the tide between two measurements';

final _now = DateTime.now();

/// The whole repository on GitHub, invented.
class _Station extends FakeReviewApi {
  Completer<void>? listGate;
  Exception? listError;
  bool isEmpty = false;

  @override
  Future<int> countOpenPullRequests(
    RepoSlug slug, {
    required String token,
  }) async => 4;

  @override
  Future<List<PullRequestInfo>> listPullRequests(
    RepoSlug slug, {
    required String token,
  }) async {
    await listGate?.future;
    if (listError case final error?) throw error;
    return [
      if (!isEmpty)
        for (final (number, title, author, isDraft) in const [
          (7, _title, 'ada', false),
          (9, 'Draw the wind rose from hourly averages', 'bruno', true),
          (
            11,
            'Warn when a station has been silent for longer than its interval '
                'allows',
            'carla',
            false,
          ),
          (12, 'Update the map tiles', 'dependency-updates[bot]', false),
        ])
          PullRequestInfo(
            number: number,
            title: title,
            author: author,
            isDraft: isDraft,
            headRef: 'feature/$number',
            headSha: 'sha$number',
            htmlUrl: 'https://github.com/meridian/station/pull/$number',
            updatedAt: _now,
          ),
    ];
  }

  @override
  Future<CheckSummary> prChecks(
    RepoSlug slug,
    String headSha, {
    required String token,
  }) async => switch (headSha) {
    'sha7' => const CheckSummary(total: 6, succeeded: 6, failed: 0, pending: 0),
    'sha9' => const CheckSummary(total: 6, succeeded: 3, failed: 0, pending: 3),
    'sha11' => const CheckSummary(
      total: 6,
      succeeded: 5,
      failed: 1,
      pending: 0,
    ),
    _ => const CheckSummary(total: 0, succeeded: 0, failed: 0, pending: 0),
  };

  @override
  Future<PullRequestDetail> getPullRequest(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => PullRequestDetail(
    number: number,
    nodeId: 'PR_7',
    title: _title,
    body:
        'The height was that of the last reading, so the curve moved in steps. '
        'It now follows a cosine between the reading before and the one after.',
    author: 'ada',
    state: 'open',
    isDraft: false,
    mergeable: true,
    mergeStateStatus: 'clean',
    baseRef: 'main',
    headRef: 'feature/tide-curve',
    headSha: 'sha7',
    htmlUrl: 'https://github.com/meridian/station/pull/7',
    createdAt: _now.subtract(const Duration(days: 3)),
    updatedAt: _now.subtract(const Duration(hours: 2)),
  );

  @override
  Future<List<WorkflowRunInfo>> listWorkflowRuns(
    RepoSlug slug, {
    required String token,
    String? branch,
  }) async => [
    for (final (id, name, status, conclusion) in const [
      (4, 'Build and test', 'completed', 'failure'),
      (3, 'Build and test', 'completed', 'success'),
      (2, 'Publish the documentation', 'completed', 'cancelled'),
      (1, 'Nightly forecasts', 'completed', 'skipped'),
    ])
      WorkflowRunInfo(
        id: id,
        name: name,
        headBranch: branch ?? 'main',
        status: status,
        conclusion: conclusion,
        htmlUrl: 'https://github.com/meridian/station/actions/runs/$id',
        createdAt: _now.subtract(const Duration(minutes: 9)),
        updatedAt: _now.subtract(const Duration(minutes: 5)),
      ),
  ];

  @override
  Future<List<WorkflowJob>> listWorkflowJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async => [
    for (final (id, name, conclusion) in const [
      (1, 'analyze', 'success'),
      (2, 'test (windows-latest)', 'failure'),
      (3, 'package', 'skipped'),
    ])
      WorkflowJob(
        id: id,
        name: name,
        status: 'completed',
        conclusion: conclusion,
        htmlUrl: 'https://github.com/meridian/station/actions/jobs/$id',
        startedAt: _now.subtract(const Duration(minutes: 9)),
        completedAt: _now.subtract(const Duration(minutes: 6)),
        steps: [
          if (conclusion != 'skipped')
            for (final (number, step, end) in [
              (1, 'Check out the code', 'success'),
              (2, 'Install Flutter', 'success'),
              (3, 'Run', conclusion),
            ])
              WorkflowStep(
                name: step,
                status: 'completed',
                conclusion: end,
                number: number,
              ),
        ],
      ),
  ];
}

ReviewThreadComment _said(
  String id,
  String author,
  String body, {
  int hours = 5,
  String diffHunk = '',
}) => ReviewThreadComment(
  id: id,
  author: author,
  body: body,
  createdAt: _now.subtract(Duration(hours: hours)),
  htmlUrl: 'https://github.com/meridian/station/pull/7#discussion_$id',
  diffHunk: diffHunk,
  isMine: author == 'ada',
);

List<ReviewThread> _threads() => [
  ReviewThread(
    id: 'before',
    path: 'lib/tide.dart',
    originalAnchor: const DiffAnchor(line: 9, side: 'RIGHT', startLine: 8),
    isOutdated: true,
    comments: [
      _said(
        'a',
        'carla',
        'Sorted by whom? The parser keeps the order of the file.',
        hours: 50,
        diffHunk:
            '@@ -6,2 +7,3 @@\n class TideTable {\n'
            '+  // Sorted by time.\n+  final List<Reading> readings;',
      ),
    ],
  ),
  ReviewThread(
    id: 'cosine',
    path: 'lib/tide.dart',
    anchor: const DiffAnchor(line: 14, side: 'RIGHT', startLine: 13),
    originalAnchor: const DiffAnchor(line: 14, side: 'RIGHT', startLine: 13),
    comments: [
      _said(
        'b',
        'bruno',
        'What if there is **no reading after**? `_around` throws on the last '
            'one. See the [note on gaps](https://example.org/gaps).\n\n'
            '```suggestion\n'
            '    final (before, after) = _around(time);\n'
            '    if (after == null) return before.height;\n'
            '    return _cosine(before, after, time);\n```',
        diffHunk:
            '@@ -11,2 +12,3 @@\n+  double heightAt(DateTime time) {\n'
            '+    final (before, after) = _around(time);\n'
            '+    return _cosine(before, after, time);',
      ),
      _said('c', 'ada', 'Good catch, I had only tried it at noon.', hours: 1),
    ],
  ),
  ReviewThread(
    id: 'old',
    path: 'lib/tide.dart',
    anchor: const DiffAnchor(line: 12, side: 'LEFT'),
    originalAnchor: const DiffAnchor(line: 12, side: 'LEFT'),
    isResolved: true,
    resolvedBy: 'ada',
    comments: [_said('d', 'carla', 'So this was the step in the curve.')],
  ),
  ReviewThread(
    id: 'file',
    path: 'lib/forecast/wind.dart',
    isOnFile: true,
    comments: [_said('e', 'carla', 'Does this belong here?')],
  ),
];

Future<void> _open(AppWindow app) async {
  app.container.read(mainViewProvider.notifier).state = MainView.github;
  await app.waitFor(find.text(_title));
  await app.tap(find.text(_title));
  await app.waitFor(find.byType(ReviewDiff));
}

Future<void> _show(AppWindow app, Finder what) async {
  app.container.read(mainViewProvider.notifier).state = MainView.github;
  await app.waitFor(what);
}

final _scenes = <String, Future<void> Function(AppWindow app, _Station api)>{
  'list': (app, _) => _show(app, find.text(_title)),
  'files': (app, _) => _open(app),
  'split': (app, _) async {
    app.container.read(diffViewModeProvider.notifier).state =
        DiffViewMode.sideBySide;
    await _open(app);
    await app.tap(find.byTooltip('Next open thread (F8)'));
    await app.tap(find.byTooltip('Next open thread (F8)'));
  },
  'reply_failed': (app, api) async {
    await _open(app);
    await app.tap(find.byTooltip('Next open thread (F8)'));
    await app.press(LogicalKeyboardKey.f8);
    api.sendError = const GitHubApiException(
      GitHubApiErrorKind.network,
      'Could not reach GitHub.',
    );
    await app.tap(find.text('Reply').last);
    await app.tester.enterText(
      find.widgetWithText(TextField, 'Reply to bruno'),
      'I take your version, thank you.',
    );
    await app.tester.pump();
    await app.press(LogicalKeyboardKey.enter, control: true);
    await app.waitFor(find.text('Retry'));
  },
  'picking': (app, _) async {
    await _open(app);
    await app.tap(find.byTooltip('Pick lines to comment on'));
    await app.press(LogicalKeyboardKey.arrowDown);
    await app.press(LogicalKeyboardKey.arrowDown, shift: true);
  },
  'review': (app, _) async {
    await _open(app);
    await app.tap(find.byTooltip('Pick lines to comment on'));
    await app.press(LogicalKeyboardKey.arrowDown);
    await app.press(LogicalKeyboardKey.enter);
    await app.tester.enterText(
      find.widgetWithText(TextField, 'Comment on line 9'),
      'Say that these are sorted.',
    );
    await app.tester.pump();
    await app.tap(find.text('Add to review'));
    if (find.text('Conversation').evaluate().isEmpty) {
      await app.tap(find.text('Review'));
    }
  },
  'limited': (app, api) async {
    api.gap = ReviewThreadsGap.limited;
    await _open(app);
  },
  'locked': (app, api) async {
    api.closed = CommentsClosed.locked;
    await _open(app);
  },
  'many_files': (app, api) async {
    api.files = [
      ...reviewFiles,
      for (var i = 1; i < 299; i++)
        PullRequestFile(
          filename: 'lib/stations/station_$i.dart',
          status: 'modified',
          additions: i,
          deletions: 1,
          changes: i + 1,
          patch: '@@ -1 +1,2 @@\n a\n+b',
        ),
    ];
    await _open(app);
  },
  'actions': (app, _) async {
    await _show(app, find.text('Actions'));
    await app.tap(find.text('Actions'));
    await app.waitFor(find.text('Nightly forecasts'));
  },
  'actions_rerun': (app, _) async {
    await _show(app, find.text('Actions'));
    await app.tap(find.text('Actions'));
    await app.tap(find.byTooltip('Re-run all jobs'));
    await app.waitFor(find.text('Re-run all jobs?'));
  },
  'run': (app, _) async {
    await _show(app, find.text('Actions'));
    await app.tap(find.text('Actions'));
    await app.tap(find.text('Build and test'));
    await app.waitFor(find.text('package'));
  },
  'empty': (app, api) async {
    api.isEmpty = true;
    await _show(app, find.text('No open pull requests'));
  },
  'no_network': (app, api) async {
    api.listError = const GitHubApiException(
      GitHubApiErrorKind.network,
      'Could not reach GitHub.',
    );
    await _show(app, find.text('GitHub does not answer'));
  },
  'loading': (app, api) async {
    api.listGate = Completer<void>();
    app.container.read(mainViewProvider.notifier).state = MainView.github;
    for (var i = 0; i < 40; i++) {
      await app.tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await app.tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(GitHubPanel), findsOneWidget);
  },
};

void main() {
  final skip = !windowFontsAvailable;
  DemoRepo? repo;

  setUpAll(() async {
    if (skip) return;
    await loadWindowFonts();
    repo = DemoRepo.create()..useGitHubOrigin();
  });
  tearDownAll(() => repo?.dispose());

  for (final MapEntry(key: name, value: scene) in _scenes.entries) {
    for (final size in const [
      Size(1000, 700),
      Size(1440, 900),
      Size(2200, 1200),
    ]) {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final shot = '${name}_${theme.name}_${size.width.toInt()}';
        testWidgets(
          shot,
          (tester) async {
            final previousComparator = goldenFileComparator;
            goldenFileComparator = PipelineScreenshotComparator('github');
            debugDefaultTargetPlatformOverride = TargetPlatform.windows;
            // Tests paint shadows as solid bands otherwise.
            debugDisableShadows = false;
            try {
              final api = _Station()..threads = _threads();
              final app = await AppWindow.open(
                tester,
                size: size,
                theme: theme,
                repoPath: repo!.path,
                gitHub: api,
                overrides: [
                  repoActiveProfileProvider.overrideWith(
                    (_, _) async => const AuthProfile(
                      id: 'p1',
                      host: 'github.com',
                      username: 'ada',
                      spec: AuthGitHubOauth('invented'),
                    ),
                  ),
                ],
              );
              // Leaving while the history loads would leave its timer.
              await app.waitFor(find.byType(GraphMap));
              await scene(app, api);
              await app.applySystemFonts();
              await expectLater(
                find.byType(GitOpenApp),
                matchesGoldenFile('$shot.png'),
              );
              api.listGate?.complete();
              await app.close();
            } finally {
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
