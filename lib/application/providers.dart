import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/auth/account_emails.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/credential_tester.dart';
import 'package:gitopen/application/auth/device_flow_controller.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/branch_visibility_provider.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/conflict_draft_store.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_dir_probe.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/lost_work.dart';
import 'package:gitopen/application/git/repo_overview_reader.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stash_safety_operations.dart';
import 'package:gitopen/application/git_lfs/git_lfs_models.dart';
import 'package:gitopen/application/git_lfs/git_lfs_operations.dart';
import 'package:gitopen/application/git_lfs/git_lfs_service.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_slug.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/launcher/repo_folder_scanner.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/application/operations/busy_notifier.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/application/watch/repo_watcher.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/application/workspaces/repo_organizer.dart';
import 'package:gitopen/application/workspaces/repo_tree_node.dart';
import 'package:gitopen/application/workspaces/repo_tree_store.dart';
import 'package:gitopen/application/workspaces/repository_registry.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/application/workspaces/workspace.dart';
import 'package:gitopen/application/workspaces/workspace_manager.dart';
import 'package:gitopen/application/workspaces/workspace_persistence.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/infrastructure/auth/auth_storage.dart';
import 'package:gitopen/infrastructure/auth/github_credential_tester.dart';
import 'package:gitopen/infrastructure/auth/github_device_flow.dart';
import 'package:gitopen/infrastructure/auth/github_user_service.dart';
import 'package:gitopen/infrastructure/auth/secure_auth_profile_store.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_preview_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_stacks.dart';
import 'package:gitopen/infrastructure/git/git_cli_commit_template_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_history_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_lost_work.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_repo_glance_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_repo_overview_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_stash_safety_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_dir_conflict_draft_store.dart';
import 'package:gitopen/infrastructure/git/git_identity_service.dart';
import 'package:gitopen/infrastructure/git/git_ignore_file.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_remote_url_reader.dart';
import 'package:gitopen/infrastructure/git/git_repo_identity_reader.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:gitopen/infrastructure/git/unattended_git_runner.dart';
import 'package:gitopen/infrastructure/git_lfs/git_cli_lfs_operations.dart';
import 'package:gitopen/infrastructure/github/github_rest_api.dart';
import 'package:gitopen/infrastructure/launcher/io_repo_folder_scanner.dart';
import 'package:gitopen/infrastructure/launcher/io_repository_validator.dart';
import 'package:gitopen/infrastructure/launcher/system_repo_launcher.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:gitopen/infrastructure/logging/app_logger_port.dart';
import 'package:gitopen/infrastructure/operations/activity_log_repository.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';
import 'package:gitopen/infrastructure/persistence/repo_tree_store_impl.dart';
import 'package:gitopen/infrastructure/persistence/repository_registry_impl.dart';
import 'package:gitopen/infrastructure/persistence/settings_repository.dart';
import 'package:gitopen/infrastructure/persistence/workspace_persistence_impl.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/infrastructure/watch/io_repo_watcher.dart';
import 'package:gitopen/ui/services/app_quitter.dart';
import 'package:gitopen/ui/services/folder_picker.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:package_info_plus/package_info_plus.dart';

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final gitProcessRunnerProvider = Provider<GitProcessRunner>((ref) {
  return GitProcessRunner();
});

final branchDeletionFlowProvider = Provider<BranchDeletionFlow>((ref) {
  return BranchDeletionFlow(
    inspector: GitCliBranchDeletionInspector(
      runner: ref.watch(gitProcessRunnerProvider),
      auth: (repo, remote) async =>
          (await ref
                  .read(authResolverProvider)
                  .resolve(RemoteRequest(repo, remote: remote)))
              .spec,
    ),
    write: ref.watch(gitWriteOperationsProvider),
    restorePoints: ref.watch(restorePointsProvider),
    stacks: ref.watch(branchStacksProvider),
  );
});

/// Which branch stands on which, and the update of a stack.
final branchStacksProvider = Provider<BranchStackOperations>((ref) {
  return GitCliBranchStacks(
    runner: ref.watch(gitProcessRunnerProvider),
    probe: ref.watch(gitDirProbeProvider),
  );
});

final restorePointsProvider = Provider<RestorePoints>((ref) {
  return GitCliRestorePoints(runner: ref.watch(gitProcessRunnerProvider));
});

final lostWorkOperationsProvider = Provider<LostWorkOperations>((ref) {
  return GitCliLostWork(runner: ref.watch(gitProcessRunnerProvider));
});

final conflictDraftStoreProvider = Provider<ConflictDraftStore>((ref) {
  return GitDirConflictDraftStore(ref.watch(gitProcessRunnerProvider));
});

final stashSafetyOperationsProvider = Provider<StashSafetyOperations>((ref) {
  return GitCliStashSafetyOperations(
    runner: ref.watch(gitProcessRunnerProvider),
  );
});

/// Reads a repo's remote URL via the git CLI (shared by the auth resolver
/// and GitHub-ness detection).
final remoteUrlReaderProvider = Provider<RemoteUrlReader>((ref) {
  return GitRemoteUrlReader(runner: ref.watch(gitProcessRunnerProvider));
});

/// GitHub REST client (token passed per call).
final gitHubApiProvider = Provider<GitHubApi>((ref) => GitHubRestApi());

/// The repo's GitHub `owner/repo` slug, or null when `origin` is missing or
/// not a github.com URL - null hides the GitHub view.
final githubSlugProvider = FutureProvider.family
    .autoDispose<RepoSlug?, RepoLocation>(
      (ref, repo) async {
        final url = await ref
            .watch(remoteUrlReaderProvider)
            .remoteUrl(repo, 'origin');
        return url == null ? null : githubSlugFromRemoteUrl(url);
      },
    );

final loggerProvider = Provider<LoggerPort>((ref) => const AppLoggerPort());

final gitReadOperationsProvider = Provider<GitReadOperations>((ref) {
  return GitCliReadOperations(runner: ref.watch(gitProcessRunnerProvider));
});

/// Re-reads the whole-file diff a hunk or line action is built from.
final workingCopyPatchReaderProvider = Provider(
  (ref) => GitCliFileReader(ref.watch(gitProcessRunnerProvider)).getPatchDiff,
);

/// Reads the diffs of some files at a time, for those near the screen.
final fileDiffsReaderProvider = Provider(
  (ref) => GitCliFileReader(ref.watch(gitProcessRunnerProvider)).getFileDiffs,
);

/// Counts the changed lines of every file without reading them.
final changeCountReaderProvider = Provider(
  (ref) => GitCliFileReader(ref.watch(gitProcessRunnerProvider)).countChanges,
);

/// Lists the files of untracked folders.
final untrackedFilesReaderProvider = Provider(
  (ref) => GitCliFileReader(ref.watch(gitProcessRunnerProvider)).untrackedFiles,
);

final gitCommitTemplateReaderProvider = Provider<GitCliCommitTemplateReader>(
  (ref) =>
      GitCliCommitTemplateReader(runner: ref.watch(gitProcessRunnerProvider)),
);

final gitIgnoreFileProvider = Provider<GitIgnoreFile>(
  (ref) => const GitIgnoreFile(),
);

final repositoryRegistryProvider = Provider<RepositoryRegistry>((ref) {
  return DriftRepositoryRegistry(ref.watch(appDatabaseProvider));
});

final repositoryValidatorProvider = Provider<RepositoryValidator>(
  (ref) => const IoRepositoryValidator(),
);

final workspacePersistenceProvider = Provider<WorkspacePersistence>((ref) {
  return DriftWorkspacePersistence(ref.watch(appDatabaseProvider));
});

final workspaceManagerProvider =
    StateNotifierProvider<WorkspaceManager, List<Workspace>>((ref) {
      return WorkspaceManager(
        ref.watch(repositoryRegistryProvider),
        ref.watch(repositoryValidatorProvider),
      );
    });

final repoTreeStoreProvider = Provider<RepoTreeStore>((ref) {
  return DriftRepoTreeStore(ref.watch(appDatabaseProvider));
});

/// The folder/repo tree the dropdown watches. Mutations persist via
/// [RepoTreeStore] then rebuild the tree.
final repoOrganizerProvider =
    StateNotifierProvider<RepoOrganizer, List<RepoTreeNode>>((ref) {
      return RepoOrganizer(ref.watch(repoTreeStoreProvider));
    });

final folderPickerProvider = Provider<FolderPicker>(
  (ref) => const SystemFolderPicker(),
);

/// Whether git cannot clone into the folder at a path, because there is
/// something in it. One that does not answer is left for git to tell about.
final folderTakenProvider = FutureProvider.autoDispose.family<bool, String>((
  ref,
  path,
) async {
  Future<bool> taken() async =>
      // A dead network folder must not hold the window.
      // ignore: avoid_slow_async_io
      switch (await FileSystemEntity.type(path)) {
        FileSystemEntityType.notFound => false,
        FileSystemEntityType.directory => !await Directory(path).list().isEmpty,
        _ => true,
      };
  try {
    return await taken().timeout(const Duration(seconds: 5));
  } on Exception {
    return false;
  }
});

/// Finds git repos directly inside a chosen folder (file-system backed).
final repoFolderScannerProvider = Provider<RepoFolderScanner>(
  (ref) => const IoRepoFolderScanner(),
);

/// Probes `.git` for in-progress-operation markers (file-system backed).
final gitDirProbeProvider = Provider<GitDirProbe>(
  (ref) => const IoGitDirProbe(),
);

/// Watches a repo's `.git` bookkeeping for external changes (auto-refresh).
final repoWatcherProvider = Provider<RepoWatcher>((ref) => IoRepoWatcher());

final gitWriteOperationsProvider = Provider<GitWriteOperations>((ref) {
  return GitCliWriteOperations(
    runner: ref.watch(gitProcessRunnerProvider),
    points: ref.watch(restorePointsProvider),
  );
});

final gitLfsOperationsProvider = Provider<GitLfsOperations>((ref) {
  return GitCliLfsOperations(runner: ref.watch(gitProcessRunnerProvider));
});

/// Pure orchestrator for Git LFS actions (progress + auth-retry), mirror of
/// [gitActionsServiceProvider].
final gitLfsServiceProvider = Provider<GitLfsService>((ref) {
  return GitLfsService(
    lfs: ref.watch(gitLfsOperationsProvider),
    resolveProfile: (request) =>
        ref.read(authResolverProvider).resolve(request),
    errorText: ref.watch(gitErrorTextProvider),
  );
});

final gitLfsStatusProvider = FutureProvider.autoDispose
    .family<GitLfsStatus, RepoLocation>((
      ref,
      repo,
    ) {
      return ref.watch(gitLfsOperationsProvider).status(repo);
    });

final gitLfsTrackedPatternsProvider = FutureProvider.autoDispose
    .family<List<GitLfsTrackedPattern>, RepoLocation>((
      ref,
      repo,
    ) {
      return ref.watch(gitLfsOperationsProvider).trackedPatterns(repo);
    });

final gitLfsFilesProvider = FutureProvider.autoDispose
    .family<List<GitLfsFile>, RepoLocation>((
      ref,
      repo,
    ) {
      return ref.watch(gitLfsOperationsProvider).files(repo);
    });

/// Extracts user-presentable text from a thrown git transport error — the
/// composition root is the one place allowed to know how to read git's
/// stderr off a `GitProcessException` (UI gets the function, not the type).
final gitErrorTextProvider = Provider<String Function(Object error)>(
  (ref) =>
      (e) => e is GitProcessException ? e.stderr : errorWords(e),
);

/// Pure orchestrator for git actions (progress + auth-retry + declarative
/// invalidation). The UI's `GitActionsController` drives it with concrete
/// ports.
final gitActionsServiceProvider = Provider<GitActionsService>(
  (ref) => _gitActions(ref, ref.watch(gitWriteOperationsProvider)),
);

/// The same actions with the same accounts, for work nobody watches: git never
/// opens a window or a prompt of its own, and its argument ends it even when it
/// hangs.
final unattendedGitActionsProvider =
    Provider<GitActionsService Function(Future<void> stop)>(
      (ref) =>
          (stop) => _gitActions(
            ref,
            GitCliWriteOperations(runner: UnattendedGitRunner(stop: stop)),
          ),
    );

GitActionsService _gitActions(Ref ref, GitWriteOperations write) =>
    GitActionsService(
      write: write,
      restorePoints: ref.read(restorePointsProvider),
      stacks: ref.read(branchStacksProvider),
      resolveProfile: (request) =>
          ref.read(authResolverProvider).resolve(request),
      errorText: ref.read(gitErrorTextProvider),
    );

final activityLogRepositoryProvider = Provider<ActivityLogRepository>((ref) {
  return ActivityLogRepository(ref.watch(appDatabaseProvider));
});

final operationsProvider =
    StateNotifierProvider<OperationsNotifier, List<RunningOperation>>((ref) {
      return OperationsNotifier(ref.watch(activityLogRepositoryProvider));
    });

/// Tracks in-flight actions so the UI can block interaction and show scoped
/// pending indicators. The anti-flicker timings come from the motion tokens.
final busyProvider = StateNotifierProvider<BusyNotifier, BusyState>((ref) {
  const motion = AppMotion.standard();
  return BusyNotifier(
    showDelay: motion.indicatorDelay,
    minVisible: motion.indicatorMinimum,
  );
});

final authStorageProvider = Provider(
  (ref) => platformAuthStorage(windows: Platform.isWindows),
);

/// Goes up when a saved account is added, renewed or deleted.
final savedAccountsChangeProvider = StateProvider<int>((_) => 0);

final authProfileStoreProvider = Provider<AuthProfileStore>((ref) {
  final storage = ref.watch(authStorageProvider);
  return SecureAuthProfileStore(
    storage: storage.secrets,
    index: storage.index,
    onChange: () {
      if (ref.mounted) ref.read(savedAccountsChangeProvider.notifier).state++;
    },
  );
});

final repoIdentityReaderProvider = Provider<RepoIdentityReader>((ref) {
  return GitRepoIdentityReader(identity: ref.watch(gitIdentityServiceProvider));
});

final authResolverProvider = Provider<AuthResolver>((ref) {
  final store = ref.watch(authProfileStoreProvider);
  return AuthResolver(
    store,
    remoteUrl: ref.watch(remoteUrlReaderProvider),
    identity: ref.watch(repoIdentityReaderProvider),
    // Always reads the current binding map from settings — closure runs once
    // per resolve, so the provider does not need to rebuild on settings change.
    bindingLookup: (repoId) =>
        ref.read(appSettingsProvider).authRepoBindings[repoId],
    log: ref.watch(loggerProvider),
  );
});

/// Cached resolve of "which profile should this repo use right now".
///
/// Use this from UI instead of calling [AuthResolver.resolveForRepo]
/// directly inside a `build()` method.  The naive `FutureBuilder(future:
/// resolver.resolveForRepo(repo))` pattern recreates the future on every
/// rebuild → completion triggers another rebuild → another future → an
/// infinite loop that spawns `git remote get-url` repeatedly and locks the
/// app.  This provider caches by [RepoLocation] (Equatable) and only
/// re-runs when the binding map actually changes.
/// Shared status fetch — provides ahead/behind for the current branch (the
/// status bar reads this) as well as the working-tree entries used by the
/// changes panel.  Centralised so multiple consumers don't each spawn a
/// `git status` of their own.  Kept, so that a repository that comes back
/// shows what it had until it is read again.
final repoStatusProvider = FutureProvider.family<RepoStatus, RepoLocation>((
  ref,
  repo,
) {
  return ref.watch(gitReadOperationsProvider).getStatus(repo);
});

/// Local branches only — always fast.  This is what the UI awaits on
/// initial repo load so the graph and sidebar render immediately.
final localBranchesProvider = FutureProvider.autoDispose
    .family<List<Branch>, RepoLocation>(
      (ref, repo) {
        appLog.i('branches: loading locals for ${repo.displayName}');
        return ref.watch(gitReadOperationsProvider).getLocalBranches(repo);
      },
    );

/// Ahead/behind per local branch — loaded in parallel so it never blocks the
/// initial branch render; the sidebar badges fill in when it resolves.
final branchDivergenceProvider = FutureProvider.autoDispose
    .family<Map<String, ({int ahead, int behind})>, RepoLocation>(
      (ref, repo) {
        return ref.watch(gitReadOperationsProvider).localBranchDivergence(repo);
      },
    );

/// Which local branch stands on which, read with one git call for all of them
/// while the branches load.
final branchParentsProvider = FutureProvider.autoDispose
    .family<BranchParents, RepoLocation>((ref, repo) async {
      final (locals, recorded) = await (
        ref.watch(localBranchesProvider(repo).future),
        ref.watch(branchStacksProvider).recordedParents(repo),
      ).wait;
      return BranchParents(
        recorded,
        branches: {for (final branch in locals) branch.name},
      );
    });

/// The branches that lack commits of their parent. Like the divergence, it
/// fills in after the branches are on screen.
final behindParentProvider = FutureProvider.autoDispose
    .family<Map<String, int?>, RepoLocation>((ref, repo) async {
      final parents = await ref.watch(branchParentsProvider(repo).future);
      if (parents.children.isEmpty) return const {};
      final locals = await ref.watch(localBranchesProvider(repo).future);
      return ref.watch(branchStacksProvider).behind(repo, parents, {
        for (final branch in locals) branch.name: ?branch.tipSha,
      });
    });

/// Remote tracking branches — may take seconds (or time out at 3s on
/// huge monorepos).  Loaded in parallel and consumed without `await` by
/// UI that wants to render incrementally.
final remoteBranchesProvider = FutureProvider.autoDispose
    .family<List<Branch>, RepoLocation>((ref, repo) {
      appLog.i('branches: loading remotes for ${repo.displayName}');
      return ref.watch(gitReadOperationsProvider).getRemoteBranches(repo);
    });

/// Combined locals + remotes.  Resolves only after BOTH lists are ready
/// (remotes is internally capped at 3s — see
/// [GitCliReadOperations.getRemoteBranches]).
///
/// IMPORTANT: this provider must NOT re-emit after first resolving.  An
/// earlier version watched [remoteBranchesProvider] as an AsyncValue and
/// re-emitted when remotes arrived; that caused every downstream provider
/// (graph, sidebar) to RE-RUN from scratch, doubling the `git log` cost
/// and blocking the UI on big repos.  Always await both `.future`s here.
final branchesProvider = FutureProvider.autoDispose
    .family<List<Branch>, RepoLocation>((
      ref,
      repo,
    ) async {
      final localsFuture = ref.watch(localBranchesProvider(repo).future);
      final remotesFuture = ref.watch(remoteBranchesProvider(repo).future);
      final locals = await localsFuture;
      final remotes = await remotesFuture;
      return [...locals, ...remotes];
    });

/// Submodules registered in the superproject (`git submodule status`).
/// Family-keyed by [RepoLocation] like the other ref providers.
final submodulesProvider = FutureProvider.autoDispose
    .family<List<Submodule>, RepoLocation>(
      (ref, repo) {
        return ref.watch(gitReadOperationsProvider).getSubmodules(repo);
      },
    );

/// The account the GitHub pages of a repository use. Git can use another one:
/// see [repoGitProfileProvider].
final repoActiveProfileProvider = FutureProvider.autoDispose
    .family<AuthProfile?, RepoLocation>((ref, repo) async {
      ref
        ..watch(appSettingsProvider.select((s) => s.authRepoBindings))
        ..watch(savedAccountsChangeProvider);
      return ref.read(authResolverProvider).resolveForGitHub(repo);
    });

/// The account git uses for the origin of a repository, as the menus name it.
final repoGitProfileProvider = FutureProvider.autoDispose
    .family<AuthProfile?, RepoLocation>((ref, repo) async {
      ref
        ..watch(appSettingsProvider.select((s) => s.authRepoBindings))
        ..watch(savedAccountsChangeProvider);
      appLog.i('auth: resolveForRepo(${repo.displayName}) starting');
      final profile = await ref.read(authResolverProvider).resolveForRepo(repo);
      appLog.i(
        'auth: resolveForRepo(${repo.displayName}) → '
        '${profile?.label ?? "none"}',
      );
      return profile;
    });

/// What "Push tags" sends. With `missing` null, the server did not tell which
/// tags it has.
typedef TagsToPush = ({
  String remote,
  List<String> urls,
  List<String> local,
  List<String>? missing,
});

/// Finds where "Push tags" goes, as git does, and asks each address there which
/// tags it has. Nobody is asked anything for it.
final tagsToPushReaderProvider =
    Provider<Future<TagsToPush> Function(RepoLocation repo)>((ref) {
      final runner = ref.watch(gitProcessRunnerProvider);
      Future<List<String>> lines(
        GitProcessRunner git,
        RepoLocation repo,
        List<String> args, {
        Map<String, String> environment = const {},
      }) async {
        final result = await git.capture(
          repo.path,
          args,
          environment: environment,
        );
        if (result.exitCode != 0) {
          throw GitProcessException(args, result.exitCode, '${result.stderr}');
        }
        return [
          for (final line in const LineSplitter().convert('${result.stdout}'))
            if (line.isNotEmpty) line,
        ];
      }

      return (repo) async {
        Future<String?> first(List<String> args) async {
          try {
            return (await lines(runner, repo, args)).firstOrNull;
          } on GitProcessException {
            return null;
          }
        }

        final branch = await first(['symbolic-ref', '-q', 'HEAD']);
        final remote =
            (branch == null
                ? null
                : await first([
                    'for-each-ref',
                    '--format=%(push:remotename)',
                    branch,
                  ])) ??
            await first(['config', '--get', 'remote.pushDefault']) ??
            'origin';
        final local = await lines(runner, repo, [
          'for-each-ref',
          '--format=%(refname:strip=2)',
          'refs/tags',
        ]);
        var urls = const <String>[];
        try {
          urls = await lines(runner, repo, [
            'remote',
            'get-url',
            '--push',
            '--all',
            remote,
          ]);
          final account = await ref
              .read(authResolverProvider)
              .resolve(RemoteRequest(repo, remote: remote, push: true));
          final helper = CredentialHelper.setup(account.spec);
          final git = UnattendedGitRunner(
            stop: Future<void>.delayed(const Duration(seconds: 20)),
          );
          final missing = <String>{};
          for (final url in urls) {
            final there = await lines(git, repo, [
              ...helper.extraArgs,
              'ls-remote',
              '--tags',
              '--refs',
              '--',
              url,
            ], environment: helper.env);
            final names = {
              for (final line in there)
                line.split('\t').last.substring('refs/tags/'.length),
            };
            missing.addAll(local.where((tag) => !names.contains(tag)));
          }
          return (
            remote: remote,
            urls: urls,
            local: local,
            missing: local.where(missing.contains).toList(),
          );
        } on GitProcessException {
          return (remote: remote, urls: urls, local: local, missing: null);
        }
      };
    });

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return SettingsRepository(ref.watch(appDatabaseProvider));
});

final appSettingsProvider =
    StateNotifierProvider<AppSettingsNotifier, AppSettingsState>((ref) {
      return AppSettingsNotifier(ref.watch(settingsRepositoryProvider));
    });

final commitDraftsProvider =
    StateNotifierProvider<CommitDrafts, Map<String, CommitDraft>>(
      (ref) => CommitDrafts(ref.watch(settingsRepositoryProvider)),
    );

final updaterProvider = Provider<GitHubReleaseUpdater>((ref) {
  return GitHubReleaseUpdater(
    // Authenticate the update check with a saved GitHub token when available
    // (5000 req/h vs the shared 60/h unauthenticated per-IP limit — the latter
    // is easily exhausted behind a corporate NAT).
    token: () async {
      try {
        final profiles = await ref
            .read(authProfileStoreProvider)
            .forHost('github.com');
        for (final p in profiles) {
          final t = githubApiToken(p.spec);
          if (t != null && t.isNotEmpty) return t;
        }
      } on Object catch (e) {
        appLog.w('updates: saved accounts unavailable: $e');
      }
      return null;
    },
  );
});

/// The update flow. It outlives the settings page that shows it.
final updateControllerProvider =
    StateNotifierProvider<UpdateController, UpdateState>((ref) {
      return UpdateController(
        updater: ref.watch(updaterProvider),
        currentVersion: () => ref.read(appVersionProvider.future),
        quit: () => ref.read(appQuitterProvider)(),
      );
    });

/// The installed app version (e.g. `0.1.25`), read from the platform package
/// metadata. Used by the update check instead of a hard-coded string.
final appVersionProvider = FutureProvider<String>((ref) async {
  final info = await PackageInfo.fromPlatform();
  return info.version;
});

final gitIdentityServiceProvider = Provider<GitIdentityService>((ref) {
  return GitIdentityService(runner: ref.watch(gitProcessRunnerProvider));
});

/// Local path + origin URL + effective git identity for a repo — what the
/// title-bar Repository info panel shows. Read on demand when the panel opens.
typedef RepoInfo = ({
  String path,
  String? originUrl,
  String? userName,
  String? userEmail,
});

final repoInfoProvider = FutureProvider.autoDispose
    .family<RepoInfo, RepoLocation>((
      ref,
      repo,
    ) async {
      final remoteReader = ref.watch(remoteUrlReaderProvider);
      final identityService = ref.watch(gitIdentityServiceProvider);
      final originUrl = await remoteReader.remoteUrl(repo, 'origin');
      final id = await identityService.readEffective(repo);
      return (
        path: repo.path,
        originUrl: originUrl,
        userName: id.name,
        userEmail: id.email,
      );
    });

final repoLauncherProvider = Provider<RepoLauncher>((ref) {
  return SystemRepoLauncher();
});

final credentialTesterProvider = Provider<CredentialTester>((ref) {
  return GitHubApiCredentialTester();
});

final gitHubUserServiceProvider = Provider<GitHubUserService>((ref) {
  return const GitHubUserService();
});

/// Builds the [DeviceFlowPort] for a GitHub OAuth device-flow sign-in with
/// the given OAuth app client id (composition root for the infrastructure
/// HTTP client, so the auth dialog never imports infrastructure).
final deviceFlowPortProvider =
    Provider<DeviceFlowPort Function(String clientId)>((ref) {
      return (clientId) =>
          GitHubDeviceFlowPort(GitHubDeviceFlow(clientId: clientId));
    });

final availableEditorsProvider = FutureProvider<List<EditorTarget>>((ref) {
  return ref.watch(repoLauncherProvider).detectAvailableEditors();
});

/// What the window frame shows besides the status: commit count, last fetch,
/// step of an operation.
final repoOverviewReaderProvider = Provider<RepoOverviewReader>((ref) {
  return GitCliRepoOverviewReader(runner: ref.watch(gitProcessRunnerProvider));
});

final fileHistoryReaderProvider = Provider<FileHistoryReader>(
  (ref) => GitCliFileHistoryReader(ref.watch(gitProcessRunnerProvider)),
);

/// Foresees a merge, a rebase or a cherry-pick without doing it.
final branchPreviewReaderProvider = Provider<BranchPreviewReader>(
  _previewReader,
);

/// Foresees the update of a stack without doing it.
final stackPreviewReaderProvider = Provider<StackPreviewReader>(
  _previewReader,
);

GitCliBranchPreviewReader _previewReader(Ref ref) => GitCliBranchPreviewReader(
  runner: ref.watch(gitProcessRunnerProvider),
  reads: ref.watch(gitReadOperationsProvider),
  probe: ref.watch(gitDirProbeProvider),
);

/// Reads a repository that need not be open.
final repoGlanceReaderProvider = Provider<RepoGlanceReader>((ref) {
  return GitCliRepoGlanceReader(runner: ref.watch(gitProcessRunnerProvider));
});

/// How many commits History can show, over the same refs. Counted again only
/// when one of them moves, appears or is hidden.
final commitCountProvider = FutureProvider.family<int, RepoLocation>((
  ref,
  repo,
) async {
  final hidden = ref.watch(hiddenRefsProvider);
  final tips = await ref.watch(
    branchesProvider(repo).selectAsync(
      (branches) => [
        for (final b in branches)
          if (!hidden.contains(b.fullName)) '${b.fullName} ${b.tipSha?.value}',
      ].join('\n'),
    ),
  );
  return ref
      .watch(repoOverviewReaderProvider)
      .countCommits(
        repo,
        refs: [
          for (final tip in tips.split('\n'))
            if (tip.isNotEmpty) tip.split(' ').first,
        ],
      );
});

/// Read again after the branches, which every fetch reloads.
final lastFetchProvider = FutureProvider.family<DateTime?, RepoLocation>((
  ref,
  repo,
) async {
  await ref.watch(localBranchesProvider(repo).future);
  return ref.watch(repoOverviewReaderProvider).lastFetch(repo);
});
