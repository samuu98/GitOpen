import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/operations/blocking_overlay.dart';
import 'package:gitopen/ui/operations/toast_overlay.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

import 'fake_settings_store.dart';
import 'operations.dart';
import 'repo_list.dart';
import 'restore_points.dart';

/// The network commands of git, held open by the test: each run is a stream
/// that says what the test says.
class HeldGit implements GitWriteOperations, GitReadOperations {
  int behind = 0;
  int? rewritten;
  PullStrategy? chosen;
  bool dirty = false;

  @override
  Future<GitResult<int?>> rewrittenIncoming(
    RepoLocation repo,
    PullStart start,
  ) async => GitSuccess(rewritten);

  @override
  Future<({int left, int right})> countDivergence(
    RepoLocation repo,
    CommitSha a,
    CommitSha b,
  ) async => (left: behind, right: 0);

  final List<String> runs = [];
  final List<PullStart> pulls = [];
  late StreamController<GitProgress> _run;

  void say(String phase, [double? fraction]) =>
      _run.add(GitProgress(phase: phase, rawLine: phase, fraction: fraction));
  void finish() => unawaited(_run.close());
  void fail(String reason) {
    _run.addError(Exception(reason));
    unawaited(_run.close());
  }

  Stream<GitProgress> _start(String run) {
    runs.add(run);
    return (_run = StreamController<GitProgress>()).stream;
  }

  @override
  Stream<GitProgress> fetch(
    RepoLocation r, {
    String? remote,
    bool all = false,
    AuthSpec? auth,
  }) => _start('fetch ${remote ?? ''}'.trim());

  @override
  Future<({String id, String? remote})?> openIntegration(
    RepoLocation r,
  ) async => null;

  @override
  Future<GitResult<PullStart>> preparePull(
    RepoLocation r, {
    PullSource? from,
  }) async => GitSuccess(
    PullStart(
      branch: from?.branch ?? 'main',
      remote: from?.remote ?? 'origin',
      source: from?.ref ?? 'refs/heads/main',
      fetched: 'refs/gitopen/pull',
    ),
  );

  @override
  Stream<GitProgress> fetchForPull(
    RepoLocation r,
    PullStart start, {
    AuthSpec? auth,
  }) {
    pulls.add(start);
    return _start('pull');
  }

  @override
  Future<GitResult<String?>> fetchedByPull(
    RepoLocation r,
    PullStart start,
    PullStrategy strategy,
  ) async {
    chosen = strategy;
    return GitSuccess(dirty ? 'a' * 40 : null);
  }

  @override
  Future<GitResult<PullStopped?>> integratePull(
    RepoLocation r,
    PullStart start,
    String sha,
    PullStrategy strategy, {
    AuthSpec? auth,
    bool stash = false,
  }) async {
    if (stash) {
      runs.add('stash and pull');
      return const GitSuccess(null);
    }
    return const GitFailure(
      GitErrorKind.dirtyWorkingTree,
      'Your local changes to the following files would be overwritten '
      'by merge:\n\twork.txt',
    );
  }

  @override
  Future<GitResult<SubmoduleUpdate?>> submodulesToUpdate(
    RepoLocation r,
    PullStart start,
  ) async => const GitSuccess(null);

  @override
  Future<void> finishPull(RepoLocation r, PullStart start) async {}

  @override
  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool pushTags = false,
    AuthSpec? auth,
  }) => _start(
    [
      'push',
      ?remote,
      ?ref,
      if (pushTags) 'tags',
    ].join(' '),
  );

  @override
  Future<GitResult<String>> pushRemote(RepoLocation r) async =>
      const GitSuccess('upstream');

  @override
  Future<GitResult<ForcePushTarget>> resolveForcePush(
    RepoLocation r, {
    String? branch,
    String? to,
  }) async => GitSuccess(
    ForcePushTarget(
      expected: behind == 0 ? null : '2' * 40,
      branch: 'main',
      sha: '1111111111111111111111111111111111111111',
      remote: to ?? 'origin',
      urls: const ['https://example.com/one.git'],
      ref: 'refs/heads/main',
      hasUpstream: true,
    ),
  );

  @override
  Future<GitResult<UnknownCommits?>> checkForcePush(
    RepoLocation r,
    ForcePushTarget target,
  ) async => const GitSuccess(null);

  @override
  Stream<GitProgress> forcePush(
    RepoLocation r,
    ForcePushTarget target, {
    AuthSpec? auth,
  }) => _start('force push ${target.branch}');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

/// Pull and Push of the bar over a window, with git held by the test.
class SyncBar {
  SyncBar._(this.container);

  final HeldGit git = HeldGit();
  final ProviderContainer container;
  static final RepoLocation repo = RepoLocation(RepoId.newId(), 'one', 'one');
  static final RepoLocation other = RepoLocation(RepoId.newId(), 'two', 'two');

  static Future<SyncBar> pump(
    WidgetTester tester, {
    AppPalette? palette,
    bool reducedMotion = false,
    double textScale = 1,
    int ahead = 0,
    bool asksFirst = false,
    Key? boundary,
  }) async {
    late final SyncBar bar;
    final container = ProviderContainer(
      overrides: [
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(
            FakeSettingsStore({'confirm_push_pull': asksFirst}),
          ),
        ),
        repoGlanceReaderProvider.overrideWithValue(FakeGlanceReader({})),
        gitReadOperationsProvider.overrideWith((ref) => bar.git),
        gitActionsServiceProvider.overrideWith(
          (ref) => GitActionsService(
            write: bar.git,
            restorePoints: FakeRestorePoints(),
            resolveProfile: (_) async => null,
            errorText: (e) => '$e'.replaceFirst('Exception: ', ''),
          ),
        ),
        repoStatusProvider.overrideWith(
          (ref, repo) => RepoStatus(
            currentBranch: 'main',
            upstream: 'origin/main',
            isDetached: false,
            isBare: false,
            entries: const [],
            ahead: ahead,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    bar = SyncBar._(container);
    // Its values load on the first read.
    container.read(appSettingsProvider);
    container.read(activeWorkspaceIdProvider.notifier).state = repo.id;
    final colors = palette ?? AppPalette.dark();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            fontFamily: AppTypography.family,
            extensions: [
              colors,
              const AppSpacing.desktop(),
              const AppRadii.desktop(),
              const AppTypography.desktop(),
              const AppMotion.standard(),
            ],
          ),
          builder: (context, app) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reducedMotion,
              textScaler: TextScaler.linear(textScale),
            ),
            child: RepaintBoundary(key: boundary, child: app),
          ),
          home: Scaffold(
            backgroundColor: colors.bg1,
            body: Stack(
              children: [
                Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Consumer(
                      builder: (context, ref, _) {
                        final open = ref.watch(activeWorkspaceIdProvider);
                        return GitToolbar(repo: open == repo.id ? repo : other);
                      },
                    ),
                  ),
                ),
                const ToastOverlay(),
                const BlockingOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return bar;
  }

  void open(RepoLocation repo) =>
      container.read(activeWorkspaceIdProvider.notifier).state = repo.id;
}
