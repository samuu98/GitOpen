// Pictures of the welcome screen, the settings, LFS, the command palette and
// every dialog, in the real window over a demo repository, written to
// build/pipeline/forms/. Nothing in them may overflow, also with larger text.
// Windows fonts are required, so it skips on CI.
//
//   flutter test test/ui/dialogs/forms_gallery_test.dart --concurrency=1
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git_identity/git_identity.dart';
import 'package:gitopen/application/git_lfs/git_lfs_models.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/command_palette/command_palette.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/dialogs/account_switcher_dialog.dart';
import 'package:gitopen/ui/dialogs/add_worktree_dialog.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/checkout_changes_dialog.dart';
import 'package:gitopen/ui/dialogs/clone_dialog.dart';
import 'package:gitopen/ui/dialogs/compare_refs_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/delete_branch_dialog.dart';
import 'package:gitopen/ui/dialogs/interactive_rebase_dialog.dart';
import 'package:gitopen/ui/dialogs/push_branch_dialog.dart';
import 'package:gitopen/ui/dialogs/reflog_dialog.dart';
import 'package:gitopen/ui/dialogs/remote_dialog.dart';
import 'package:gitopen/ui/dialogs/remove_worktree_dialog.dart';
import 'package:gitopen/ui/dialogs/repo_info_dialog.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/github/pull_request_forms.dart';
import 'package:gitopen/ui/settings/key_combination_capture.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/shell/shell.dart';
import 'package:gitopen/ui/welcome/welcome_screen.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/demo_repo.dart';
import '../../_helpers/screenshot.dart';

const _accounts = [
  AuthProfile(
    id: 'a',
    host: 'github.com',
    username: 'tilde-ravn',
    spec: AuthGitHubOauth('t'),
    emails: {'tilde@meridian.dev'},
  ),
  AuthProfile(
    id: 'b',
    host: 'github.com',
    username: 'meridian-bot',
    spec: AuthSsh(privateKeyPath: 'D:/keys/meridian'),
  ),
];

class _Accounts implements AuthProfileStore {
  @override
  Future<List<AuthProfile>> list() async => _accounts;

  @override
  Future<List<AuthProfile>> forHost(String host) async =>
      host == 'github.com' ? _accounts : const [];

  @override
  Future<AuthProfile?> get(String id) async =>
      _accounts.where((a) => a.id == id).firstOrNull;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Pictures never write credentials');
}

class _Clone implements GitWriteOperations {
  StreamController<GitProgress> progress = StreamController();

  @override
  Stream<GitProgress> clone(String url, String destination, {AuthSpec? auth}) =>
      progress.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Pictures never write to a repository');
}

const _installer = ReleaseAsset(
  name: 'GitOpen-Setup-9.9.9.exe',
  downloadUrl: 'x',
  sizeBytes: 1,
  sha256: 'ab',
);

class _Updater extends GitHubReleaseUpdater {
  final Completer<void> download = Completer();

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
  }) {
    onProgress?.call(0.4);
    return download.future;
  }
}

/// The window on its way through the scenes, each ending in a picture.
class _Tour {
  _Tour(this.app, this.suffix, this.clone, this.updater);

  final AppWindow app;
  final String suffix;
  final _Clone clone;
  final _Updater updater;

  WidgetTester get tester => app.tester;
  BuildContext get shell => tester.element(find.byType(Shell));

  Future<void> picture(String name) async {
    await app.applySystemFonts();
    await expectLater(
      find.byType(GitOpenApp),
      matchesGoldenFile('${name}_$suffix.png'),
    );
  }

  /// Opens a dialog, takes its picture and closes it.
  Future<void> dialog(
    String name,
    Future<Object?> Function() open, {
    Future<void> Function()? then,
  }) async {
    unawaited(open());
    await app.waitFor(find.byType(Dialog));
    await then?.call();
    await picture(name);
    Navigator.of(shell, rootNavigator: true).pop();
    await app.settle();
    expect(find.byType(Dialog), findsNothing);
  }

  Future<void> settings(RepoLocation repo) async {
    final container = app.container;
    final settings = container.read(appSettingsProvider.notifier);
    await tester.runAsync(
      () => settings.addGitIdentity(
        const GitIdentity(
          label: 'Work',
          name: 'Tilde Ravn',
          email: 'tilde@meridian.dev',
        ),
      ),
    );
    container.read(settingsOpenProvider.notifier).state = true;
    await app.waitFor(find.text('Reduce motion'));
    await picture('settings_general');
    for (final (label, name) in [
      ('Keybindings', 'keybindings'),
      ('Git identity', 'identity'),
      ('Authentication', 'accounts'),
      ('GitHub', 'github'),
      ('About', 'about'),
      ('Updates', 'updates'),
    ]) {
      await app.tap(find.widgetWithText(AppInteractiveSurface, label));
      await app.waitFor(find.byType(SettingsPage));
      await picture('settings_$name');
    }
    await app.tap(find.text('Check now'));
    await app.tap(find.text('Download & install'));
    await picture('update_question');
    await app.tap(find.text('Update & restart'));
    await picture('update_downloading');
    updater.download.completeError(StateError('the connection was closed'));
    await app.settle();
    await picture('update_failed');
    await dialog(
      'key_capture',
      () => showDialog<void>(
        context: shell,
        builder: (_) => KeyCombinationCapture(
          onCaptured: (_) {},
          onCancel: () {},
        ),
      ),
    );
    container.read(settingsOpenProvider.notifier).state = false;
  }

  Future<void> cloning() async {
    unawaited(CloneDialog.show(shell));
    await app.waitFor(find.byType(Dialog));
    await picture('clone');
    final fields = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(
      fields.at(0),
      'https://github.com/meridian/tides.git',
    );
    await tester.enterText(fields.at(1), r'D:\work');
    await tester.tap(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.text('Clone'),
      ),
    );
    await tester.pump();
    clone.progress.add(
      const GitProgress(
        phase: 'Receiving objects',
        rawLine: '',
        fraction: 0.42,
      ),
    );
    await app.settle();
    await picture('clone_progress');
    clone.progress.addError(StateError('Could not resolve host: github.com'));
    await app.settle();
    await picture('clone_failed');
    Navigator.of(shell, rootNavigator: true).pop();
    await app.settle();
  }

  Future<void> dialogs(RepoLocation repo) async {
    final read = app.container.read(gitReadOperationsProvider);
    final branches = (await tester.runAsync(
      () => read.getLocalBranches(repo),
    ))!;
    Branch named(String name) => branches.firstWhere((b) => b.name == name);
    final current = branches.firstWhere((b) => b.isCurrent);
    final other = named('feature/wind-rose');

    await dialog('palette', () => CommandPalette.show(shell));
    await dialog(
      'branch_create',
      () => BranchCreateDialog.show(shell, repo, at: current.tipSha),
    );
    await dialog('tag_create', () => TagCreateDialog.show(shell, repo));
    await dialog('remote_add', () => RemoteDialog.showAdd(shell));
    await dialog(
      'push_branch',
      () => PushBranchDialog.show(shell, shell as WidgetRef, repo),
    );
    await dialog('reflog', () => ReflogDialog.show(shell, repo));
    await dialog('repo_info', () => RepoInfoDialog.show(shell, repo: repo));
    await dialog(
      'compare',
      () => CompareRefsDialog.show(shell, repo: repo, from: current, to: other),
    );
    await dialog('add_worktree', () => AddWorktreeDialog.show(shell, repo));
    await dialog(
      'checkout_changes',
      () => CheckoutChangesDialog.show(
        shell,
        'feature/wind-rose',
        changed: [
          'docs/data-sources.md',
          for (var i = 1; i < 13; i++) 'src/charts/panel_$i.ts',
        ],
      ),
    );
    await dialog(
      'interactive_rebase',
      () => InteractiveRebaseDialog.show(
        shell,
        repo: repo,
        onto: other.tipSha!,
      ),
    );
    await dialog(
      'delete_branches',
      () => DeleteBranchesDialog.show(
        shell,
        repo: repo,
        branches: [named('feature/offline-cache'), other],
        allBranches: branches,
      ),
      then: () =>
          app.waitFor(find.textContaining(RegExp('only here|No commits'))),
    );
    await dialog(
      'remove_worktree',
      () => RemoveWorktreeDialog.show(
        shell,
        repo: repo,
        worktree: const Worktree(path: r'D:\work\tides-fix', branch: 'fix'),
      ),
    );
    await dialog('credential', () => AuthDialog.show(shell, 'github.com'));
    await dialog(
      'credential_token',
      () => AuthDialog.show(shell, 'git.meridian.dev'),
    );
    await dialog(
      'account_switcher',
      () => AccountSwitcherDialog.show(
        shell,
        host: 'github.com',
        contextMessage: 'This account cannot push to meridian/tides.',
        currentProfileId: 'a',
      ),
    );
    await dialog(
      'pull_request',
      () => showCreatePullRequestDialog(
        shell,
        send: (_) => throw UnimplementedError(),
      ),
    );
    TestGesture? held;
    await dialog(
      'hold',
      () => ConfirmDialog.show(
        shell,
        title: 'Discard all changes not taken yet?',
        body: 'This will restore 4 files. A restore point is taken first.',
        confirmLabel: 'Discard all',
        hold: true,
      ),
      then: () async {
        held = await tester.startGesture(
          tester.getCenter(find.byType(HoldButton)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      },
    );
    await held?.up();
  }
}

void main() {
  final skip = !windowFontsAvailable;
  DemoRepo? demo;

  setUpAll(() async {
    if (skip) return;
    await loadWindowFonts();
    demo = DemoRepo.create();
  });
  tearDownAll(() => demo?.dispose());

  for (final (size, theme, textScale) in [
    for (final size in const [Size(1000, 700), Size(1440, 900)])
      for (final theme in [AppTheme.light, AppTheme.dark]) (size, theme, 1.0),
    (const Size(1000, 700), AppTheme.light, 1.3),
  ]) {
    final suffix =
        '${theme.name}_${size.width.toInt()}'
        '${textScale == 1 ? '' : '_large_text'}';
    testWidgets(
      suffix,
      (tester) async {
        final previousComparator = goldenFileComparator;
        goldenFileComparator = PipelineScreenshotComparator('forms');
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        // Tests paint shadows as solid bands otherwise.
        debugDisableShadows = false;
        final overflows = <String>[];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          if (details.exceptionAsString().contains('overflowed by')) {
            overflows.add(details.toString());
          } else {
            previousOnError?.call(details);
          }
        };
        try {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final clone = _Clone();
          final updater = _Updater();
          final app = await AppWindow.open(
            tester,
            size: size,
            theme: theme,
            repoPath: demo!.path,
            accounts: _Accounts(),
            updater: updater,
            overrides: [
              gitWriteOperationsProvider.overrideWithValue(clone),
              folderTakenProvider.overrideWith((ref, path) => false),
              gitLfsStatusProvider.overrideWith(
                (ref, repo) async => const GitLfsStatus(
                  isInstalled: true,
                  version: '3.6.1',
                  isRepoConfigured: true,
                  hasAttributes: true,
                ),
              ),
              gitLfsTrackedPatternsProvider.overrideWith(
                (ref, repo) async => const [
                  GitLfsTrackedPattern(
                    pattern: '*.psd',
                    attributes: 'filter=lfs diff=lfs merge=lfs -text',
                    source: '.gitattributes',
                  ),
                  GitLfsTrackedPattern(
                    pattern: 'tiles/**/*.png',
                    attributes: 'filter=lfs diff=lfs merge=lfs -text',
                    source: '.gitattributes',
                  ),
                ],
              ),
              gitLfsFilesProvider.overrideWith(
                (ref, repo) async => const [
                  GitLfsFile(
                    oid: '4d7a21',
                    path: 'design/wind-rose.psd',
                    sizeLabel: '18 MB',
                  ),
                  GitLfsFile(
                    oid: '9b20cc',
                    path: 'tiles/8/132/84.png',
                    sizeLabel: '212 KB',
                  ),
                ],
              ),
            ],
          );
          final container = app.container;
          final repo = container.read(workspaceManagerProvider).single.location;
          final tour = _Tour(app, suffix, clone, updater);
          await app.waitFor(find.byType(GraphMap));
          await tour.dialogs(repo);
          container.read(mainViewProvider.notifier).state = MainView.lfs;
          await app.waitFor(find.text('design/wind-rose.psd'));
          await tour.picture('lfs');
          await tour.settings(repo);
          container.read(activeWorkspaceIdProvider.notifier).state = null;
          await app.waitFor(find.byType(WelcomeScreen));
          await tour.picture('welcome');
          await tour.cloning();
          await app.close();
          expect(overflows, isEmpty);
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
