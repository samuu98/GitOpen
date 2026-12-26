import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git_lfs/git_lfs_models.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/shell/side_rail.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/operations.dart';

const _repo = RepoLocation(RepoId('repo'), 'unused', 'repo');
const _slug = (owner: 'meridian', repo: 'station');

class _Updates extends UpdateController {
  _Updates()
    : super(
        updater: GitHubReleaseUpdater(),
        currentVersion: () async => '1.0.0',
        quit: () async {},
      );

  void find() => state = const UpdateState(
    update: AppRelease(version: '9.9.9', assets: []),
  );
}

/// Hosts the rail with what it reads stubbed, so it stays off the `git` CLI.
/// [onPulls] tells when the list of pull requests is asked for, and [api]
/// counts the open ones.
Future<ProviderContainer> _pump(
  WidgetTester tester, {
  RepoLocation? repo = _repo,
  int changed = 0,
  int stashes = 0,
  bool github = false,
  bool lfs = false,
  VoidCallback? onPulls,
  GitHubApi? api,
  Future<DateTime?> Function()? lastFetch,
  UpdateController? updates,
}) async {
  final container = ProviderContainer(
    overrides: [
      if (updates != null)
        updateControllerProvider.overrideWith((_) => updates),
      appSettingsProvider.overrideWith(
        (_) => AppSettingsNotifier(FakeSettingsStore()),
      ),
      repoStatusProvider(_repo).overrideWith(
        (_) async => RepoStatus(
          isDetached: false,
          isBare: false,
          currentBranch: 'main',
          entries: [
            for (var i = 0; i < changed; i++)
              WorkingFileEntry(
                path: 'file_$i.dart',
                indexState: WorkingFileState.unmodified,
                workingTreeState: WorkingFileState.modified,
              ),
          ],
        ),
      ),
      operationsProvider.overrideWith(
        (_) => OperationsNotifier(InMemoryActivityLog()),
      ),
      sidebarDataProvider(_repo).overrideWith(
        (_) async => SidebarData(
          [],
          [],
          [],
          [
            for (var i = 0; i < stashes; i++)
              Stash(
                index: i,
                sha: CommitSha('aaaa'),
                message: 'Draft',
                createdAt: DateTime.utc(2026),
              ),
          ],
          [],
          [],
        ),
      ),
      githubSlugProvider(
        _repo,
      ).overrideWith((_) async => github ? _slug : null),
      repoActiveProfileProvider(_repo).overrideWith(
        (_) async => const AuthProfile(
          id: 'profile',
          host: 'github.com',
          username: 'ada',
          spec: AuthHttpsPat(username: 'ada', token: 'secret'),
        ),
      ),
      gitHubApiProvider.overrideWithValue(api ?? _Counter(() => 0)),
      lastFetchProvider(
        _repo,
      ).overrideWith((_) => lastFetch?.call() ?? Future.value()),
      githubPullRequestsProvider.overrideWith((_, _) async {
        onPulls?.call();
        return [
          for (var i = 1; i <= 2; i++)
            PullRequestInfo(
              number: i,
              title: 'Wind $i',
              author: 'ada',
              headRef: 'feature/$i',
              isDraft: false,
              headSha: 'aaaa',
              htmlUrl: 'https://example.org/$i',
              updatedAt: DateTime.utc(2026),
            ),
        ];
      }),
      gitLfsStatusProvider(_repo).overrideWith(
        (_) async => GitLfsStatus(
          isInstalled: true,
          version: '3.6.1',
          isRepoConfigured: lfs,
          hasAttributes: false,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(
          body: Align(
            alignment: Alignment.centerLeft,
            child: SideRail(repo: repo),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

/// Counts the open pull requests, and answers nothing else.
class _Counter implements GitHubApi {
  _Counter(this.count);

  final int Function() count;
  int asked = 0;

  @override
  Future<int> countOpenPullRequests(
    RepoSlug slug, {
    required String token,
  }) async {
    asked++;
    return count();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('${invocation.memberName} is not faked');
}

List<String> _labels(WidgetTester tester) => [
  for (final surface in tester.widgetList<AppInteractiveSurface>(
    find.byType(AppInteractiveSurface),
  ))
    surface.semanticLabel!,
];

void main() {
  testWidgets('shows the views in order, with their shortcuts', (tester) async {
    await _pump(tester, github: true, lfs: true);
    expect(_labels(tester), [
      'History',
      'Changes',
      'Pull requests',
      'Stashes',
      'Branches',
      'Activity',
      'Git LFS',
      'Settings',
    ]);
    for (final tooltip in [
      'History (Ctrl+1)',
      'Changes (Ctrl+2)',
      'Pull requests (Ctrl+3)',
      'Stashes (Ctrl+Shift+B)',
      'Branches (Ctrl+B)',
      'Activity (Ctrl+4)',
      'Git LFS (Ctrl+5)',
      'Settings (Ctrl+,)',
    ]) {
      expect(find.byTooltip(tooltip), findsOneWidget, reason: tooltip);
    }
  });

  testWidgets('GitHub and LFS have a place only where they are used', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.bySemanticsLabel('Pull requests'), findsNothing);
    expect(find.bySemanticsLabel('Git LFS'), findsNothing);
  });

  testWidgets('the view shown keeps its place in a repository without it', (
    tester,
  ) async {
    final container = await _pump(tester);
    for (final (view, label) in [
      (MainView.github, 'Pull requests'),
      (MainView.lfs, 'Git LFS'),
    ]) {
      container.read(mainViewProvider.notifier).state = view;
      await tester.pumpAndSettle();
      expect(_labels(tester), contains(label));
    }
    container.read(mainViewProvider.notifier).state = MainView.graph;
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Pull requests'), findsNothing);
    expect(find.bySemanticsLabel('Git LFS'), findsNothing);
  });

  testWidgets('counts show in a badge and are said in words', (tester) async {
    await _pump(tester, changed: 3, stashes: 120);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('99+'), findsOneWidget);
    expect(find.bySemanticsLabel('Changes, 3 files changed'), findsOneWidget);
    expect(find.bySemanticsLabel('Stashes, 120 saved'), findsOneWidget);
  });

  testWidgets('a newer version marks Settings, also in words', (tester) async {
    final updates = _Updates();
    await _pump(tester, updates: updates);
    expect(find.bySemanticsLabel('Settings'), findsOneWidget);
    updates.find();
    await tester.pump();
    expect(find.bySemanticsLabel('Settings, update available'), findsOne);
  });

  testWidgets('nothing to count, no badge', (tester) async {
    await _pump(tester);
    expect(find.text('0'), findsNothing);
    expect(find.bySemanticsLabel('Changes'), findsOneWidget);
  });

  testWidgets('counts pull requests before their list opens, and after a '
      'fetch', (tester) async {
    var asked = 0;
    var open = 3;
    var fetched = DateTime.utc(2026);
    final api = _Counter(() => open);
    final container = await _pump(
      tester,
      github: true,
      onPulls: () => asked++,
      api: api,
      lastFetch: () async => fetched,
    );
    expect(find.bySemanticsLabel('Pull requests, 3 open'), findsOneWidget);
    expect((api.asked, asked), (1, 0));

    // The list knows better than an earlier count, also once it is gone.
    final list = container.listen(
      githubPullRequestsProvider((slug: _slug, token: 'secret')),
      (_, _) {},
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Pull requests, 2 open'), findsOneWidget);
    list.close();
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Pull requests, 2 open'), findsOneWidget);
    expect((api.asked, asked), (1, 1));

    // Reading the date again is no fetch; a later date is.
    container.invalidate(lastFetchProvider(_repo));
    await tester.pumpAndSettle();
    expect(api.asked, 1);
    open = 5;
    fetched = DateTime.utc(2027);
    container.invalidate(lastFetchProvider(_repo));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Pull requests, 5 open'), findsOneWidget);
    expect(api.asked, 2);
  });

  testWidgets('a count that fails leaves no number', (tester) async {
    final failing = _Counter(
      () => throw const GitHubApiException(GitHubApiErrorKind.network, 'Down'),
    );
    await _pump(tester, github: true, api: failing);
    await tester.pump(const Duration(minutes: 1));
    expect(find.bySemanticsLabel('Pull requests'), findsOneWidget);
    expect(failing.asked, 1);
  });

  testWidgets('elsewhere than on GitHub nothing is counted', (tester) async {
    final other = _Counter(() => 4);
    await _pump(tester, api: other);
    expect(other.asked, 0);
  });

  testWidgets('a click shows the view, and leaves the settings', (
    tester,
  ) async {
    final container = await _pump(tester);
    bool selected(String label) => tester
        .widgetList<AppInteractiveSurface>(find.byType(AppInteractiveSurface))
        .singleWhere((surface) => surface.semanticLabel == label)
        .selected;
    expect(selected('History'), isTrue);

    await tester.tap(find.bySemanticsLabel('Settings'));
    await tester.pumpAndSettle();
    expect(container.read(settingsOpenProvider), isTrue);
    expect(selected('Settings'), isTrue);
    expect(selected('History'), isFalse);

    await tester.tap(find.bySemanticsLabel('Activity'));
    await tester.pumpAndSettle();
    expect(container.read(settingsOpenProvider), isFalse);
    expect(container.read(mainViewProvider), MainView.activity);
    expect(selected('Activity'), isTrue);
  });

  testWidgets('focus shows as a ring, the arrows go around', (tester) async {
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    final box = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is LineIcon && w.icon == LineIcons.settings,
        ),
        matching: find.byType(AnimatedContainer),
      ),
    );
    expect(
      (box.decoration! as BoxDecoration).border!.top.color,
      AppPalette.dark().interactionFocusRing,
    );
  });

  testWidgets('without a repository only what needs none', (tester) async {
    final container = await _pump(tester, repo: null);
    expect(_labels(tester), ['Welcome', 'Activity', 'Settings']);
    bool welcome() => tester
        .widgetList<AppInteractiveSurface>(find.byType(AppInteractiveSurface))
        .singleWhere((surface) => surface.semanticLabel == 'Welcome')
        .selected;
    expect(welcome(), isTrue);
    container.read(mainViewProvider.notifier).state = MainView.repositories;
    await tester.pumpAndSettle();
    expect(welcome(), isFalse);
  });
}
