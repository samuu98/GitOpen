import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/application/workspaces/repository_registry.dart';
import 'package:gitopen/application/workspaces/workspace_manager.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/repository_validator.dart';
import '../../_helpers/restore_points.dart';

const _repo = RepoLocation(RepoId('repo'), 'unused', 'repo');

const _target = ForcePushTarget(
  branch: 'local-name',
  sha: '1234567890',
  remote: 'fork',
  urls: ['https://user:secret@example.com/r.git'],
  ref: 'refs/heads/server-name',
  hasUpstream: true,
  tracking: 'refs/remotes/fork/server-name',
  expected: 'abcdef0123',
);

class _Registry implements RepositoryRegistry {
  @override
  Future<List<RepoLocation>> list() async => const [_repo];

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Settings implements SettingsStore {
  @override
  Future<Map<String, dynamic>> readAll() async => {};

  @override
  Future<void> put(String key, dynamic value) async {}
}

class _Write implements GitWriteOperations {
  GitResult<ForcePushTarget> target = const GitSuccess(_target);

  @override
  Future<GitResult<ForcePushTarget>> resolveForcePush(
    RepoLocation r, {
    String? branch,
    String? to,
  }) async => target;

  @override
  dynamic noSuchMethod(Invocation i) =>
      fail('Unexpected write: ${i.memberName}');
}

class _Actions implements GitActionsController {
  final pushed = <ForcePushTarget>[];
  int pulls = 0;

  @override
  Future<ActionResult> pull(
    BuildContext context,
    RepoLocation repo, {
    PullSource? from,
    Future<({PullSource? from})?> Function()? confirm,
  }) async {
    if (confirm != null && await confirm() == null) {
      return const ActionResult(ActionOutcome.failed);
    }
    pulls++;
    return const ActionResult(ActionOutcome.success);
  }

  @override
  Future<ActionResult> forcePush(
    BuildContext context,
    RepoLocation repo,
    ForcePushTarget target,
  ) async {
    pushed.add(target);
    return const ActionResult(ActionOutcome.success);
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      fail('Unexpected action: ${i.memberName}');
}

void main() {
  test('only force push follows the divider', () {
    final entries = pushActions(_repo);
    expect(entries, [
      isA<AppMenuItem<Object>>().having((e) => e.danger, 'danger', false),
      isA<AppMenuItem<Object>>().having((e) => e.danger, 'danger', false),
      isA<AppMenuDivider<Object>>(),
      isA<AppMenuItem<Object>>().having((e) => e.danger, 'danger', true),
    ]);
  });

  testWidgets('a force push confirms the exact target and pushes that one', (
    tester,
  ) async {
    final writes = _Write();
    final actions = _Actions();
    final operations = OperationsNotifier(InMemoryActivityLog());
    final container = ProviderContainer(
      // The other toolbar menus have no repository to read here.
      retry: (_, _) => null,
      overrides: [
        workspaceManagerProvider.overrideWith(
          (ref) => WorkspaceManager(
            _Registry(),
            const PassThroughRepositoryValidator(),
          ),
        ),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(_Settings()),
        ),
        gitActionsControllerProvider.overrideWithValue(actions),
        gitActionsServiceProvider.overrideWithValue(
          GitActionsService(
            write: writes,
            restorePoints: FakeRestorePoints(),
            resolveProfile: (_) async => null,
            errorText: (error) => '$error',
          ),
        ),
        operationsProvider.overrideWith((ref) => operations),
      ],
    );
    addTearDown(container.dispose);
    await container.read(workspaceManagerProvider.notifier).loadAll();
    container.read(activeWorkspaceIdProvider.notifier).state = _repo.id;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: GitToolbar(repo: _repo)),
        ),
      ),
    );

    Future<void> force() async {
      await tester.tap(find.byTooltip('More push options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Force push (--force-with-lease)'));
      await tester.pumpAndSettle();
    }

    await force();
    for (final part in [
      'server-name',
      'fork',
      'local-name',
      '1234567',
      'last seen at abcdef0',
    ]) {
      expect(find.textContaining(part), findsOneWidget);
    }
    expect(find.textContaining('not known here'), findsNothing);
    expect(find.textContaining('secret'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(actions.pushed, isEmpty);

    await force();
    await holdToConfirm(tester, 'Force push');
    await tester.pumpAndSettle();
    expect(actions.pushed, [_target]);

    writes.target = GitSuccess(
      ForcePushTarget(
        branch: _target.branch,
        sha: _target.sha,
        remote: _target.remote,
        urls: _target.urls,
        ref: _target.ref,
        hasUpstream: false,
      ),
    );
    await force();
    expect(find.textContaining('not known here'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    writes.target = const GitFailure(GitErrorKind.other, 'not on a branch');
    await force();
    expect(find.text('Force push'), findsNothing);
    expect(operations.state.single.errorMessage, 'not on a branch');
  });

  testWidgets('a way to pull is told, and kept only once confirmed', (
    tester,
  ) async {
    final actions = _Actions();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(_Settings()),
        ),
        gitActionsControllerProvider.overrideWithValue(actions),
        repoStatusProvider.overrideWith(
          (_, _) => const RepoStatus(
            currentBranch: 'main',
            upstream: 'origin/main',
            ahead: 1,
            isDetached: false,
            isBare: false,
            entries: [],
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
          home: const Scaffold(body: GitToolbar(repo: _repo)),
        ),
      ),
    );
    DefaultPullStrategy kept() =>
        container.read(appSettingsProvider).defaultPullStrategy;
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    const said = {
      DefaultPullStrategy.rebase: 'This rebases',
      DefaultPullStrategy.ffOnly: 'only if it can fast-forward',
      DefaultPullStrategy.merge: 'This merges',
    };
    for (final (way, label) in [
      (DefaultPullStrategy.rebase, 'Pull with a rebase'),
      (DefaultPullStrategy.ffOnly, 'Pull only as a fast-forward'),
      (DefaultPullStrategy.merge, 'Pull with a merge'),
    ]) {
      final before = kept();
      final pulls = actions.pulls;
      for (final answer in ['Cancel', 'Pull']) {
        await tap(find.byTooltip('Fetch (F5) and ways to pull'));
        await tap(find.text(label));
        for (final MapEntry(:key, value: words) in said.entries) {
          expect(
            find.textContaining(words),
            key == way ? findsOneWidget : findsNothing,
            reason: '$label: $words',
          );
        }
        await tap(find.text(answer).last);
        expect(kept(), answer == 'Pull' ? way : before, reason: label);
        expect(actions.pulls, answer == 'Pull' ? pulls + 1 : pulls);
      }
      // The plain Pull says what it will do from now on.
      await tap(find.text('Pull'));
      expect(find.textContaining(said[way]!), findsOneWidget);
      await tap(find.text('Cancel'));
    }
  });

  testWidgets('Pull names the branch it pulls and how', (tester) async {
    for (final (way, ahead, tooltip, body) in [
      (
        DefaultPullStrategy.merge,
        1,
        'Pull fork/tide with a merge',
        'This merges the latest changes from fork/tide',
      ),
      (
        DefaultPullStrategy.merge,
        0,
        'Pull fork/tide as a fast-forward',
        'This moves the current branch forward to the latest changes from '
            'fork/tide',
      ),
      (
        DefaultPullStrategy.rebase,
        0,
        'Pull fork/tide with a rebase',
        'onto the latest changes from fork/tide',
      ),
      (
        DefaultPullStrategy.ffOnly,
        1,
        'Pull fork/tide only as a fast-forward',
        'only if it can fast-forward',
      ),
    ]) {
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appSettingsProvider.overrideWith(
            (ref) => AppSettingsNotifier(_Settings()),
          ),
          gitActionsControllerProvider.overrideWithValue(_Actions()),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
          repoStatusProvider.overrideWith(
            (ref, repo) => RepoStatus(
              currentBranch: 'main',
              isDetached: false,
              isBare: false,
              entries: const [],
              ahead: ahead,
              upstream: 'fork/tide',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final settings = container.read(appSettingsProvider.notifier);
      await settings.loaded;
      await settings.setDefaultPullStrategy(way);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          key: ValueKey(tooltip),
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: GitToolbar(repo: _repo)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('$tooltip (Ctrl+Shift+L)'), findsOneWidget);
      expect(find.byTooltip('Push to origin (Ctrl+Shift+P)'), findsOneWidget);
      await tester.tap(find.text('Pull'));
      await tester.pumpAndSettle();
      expect(find.text('Pull fork/tide into main?'), findsOneWidget);
      expect(find.textContaining(body), findsOneWidget, reason: tooltip);
    }
  });
}
