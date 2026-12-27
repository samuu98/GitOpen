import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/workspace.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/common/repository_path.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/clone_dialog.dart';
import 'package:gitopen/ui/repositories/missing_folder.dart';
import 'package:gitopen/ui/repositories/no_history_dialog.dart';
import 'package:gitopen/ui/repositories/repos_folder.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/welcome/workspace_ready.dart';

class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key});

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  bool _busy = false;
  bool _pendingInit = false;
  String? _pendingPath;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final recents = ref.watch(workspaceManagerProvider);
    ref.listen(openingReposFolderProvider, (_, opening) {
      if (opening) setState(() => _error = null);
    });
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(spacing.xl),
        child: Column(
          children: [
            AppMark(size: spacing.xxl * 2),
            SizedBox(height: spacing.lg),
            Text(
              'Welcome to GitOpen',
              style: typography.pageTitle.copyWith(color: palette.fg0),
            ),
            SizedBox(height: spacing.xs),
            Text(
              'Open, clone or create a repository to begin.',
              style: typography.message.copyWith(color: palette.fg2),
            ),
            SizedBox(height: spacing.xl),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: spacing.sm,
              runSpacing: spacing.sm,
              children: [
                OpenRepositoryButton(onPressed: _busy ? null : _openRepo),
                AppButton.secondary(
                  icon: Icons.folder_copy_outlined,
                  label: 'Open folder of repos',
                  onPressed: _busy
                      ? null
                      : () => unawaited(ref.read(reposFolderProvider).pick()),
                ),
                AppButton.secondary(
                  icon: Icons.download,
                  label: 'Clone',
                  onPressed: () => CloneDialog.show(context),
                ),
                AppButton.secondary(
                  icon: Icons.add,
                  label: 'Create',
                  onPressed: _busy ? null : _initRepo,
                ),
              ],
            ),
            if (_busy) ...[
              SizedBox(height: spacing.xl),
              const AppLoadingState.detail(),
              SizedBox(height: spacing.sm),
              Text(
                'Opening repository…',
                style: typography.body.copyWith(color: palette.fg2),
              ),
            ],
            if (_error != null) ...[
              SizedBox(height: spacing.xl),
              AppErrorState(
                message: 'Could not load repository',
                detail: _error,
                onRetry: _retry,
              ),
            ],
            if (recents.isNotEmpty)
              _RecentRepos(recents: recents, onOpen: _openPath),
          ],
        ),
      ),
    );
  }

  Future<void> _openRepo() async {
    final picker = ref.read(folderPickerProvider);
    final path = await picker.pickFolder('Open repository');
    if (path != null && mounted) await _openPath(path);
  }

  /// `git init` in a picked folder, then open it as a workspace. Failures are
  /// surfaced through the shared operations/toast system, like every other git
  /// action — not a one-off SnackBar.
  Future<void> _initRepo() async {
    final picker = ref.read(folderPickerProvider);
    final path = await picker.pickFolder('Initialize repository');
    if (path == null || !mounted) return;
    await _openPath(path, initialize: true);
  }

  Future<void> _retry() async {
    final path = _pendingPath;
    if (path == null) return;
    await _openPath(path, initialize: _pendingInit, retry: true);
  }

  Future<void> _openPath(
    String path, {
    bool initialize = false,
    bool retry = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _pendingPath = path;
      _pendingInit = initialize;
    });
    final ops = ref.read(operationsProvider.notifier);
    final active = ref.read(activeWorkspaceIdProvider.notifier);
    final manager = ref.read(workspaceManagerProvider.notifier);
    final organizer = ref.read(repoOrganizerProvider.notifier);
    final write = ref.read(gitWriteOperationsProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    final awaited = askForRepository(container);
    Object? unopened;
    final opId = ops.start(
      OpKind.other,
      initialize ? 'Initialize repository' : 'Open repository',
    );
    try {
      if (initialize) {
        final result = await write.initRepo(path);
        if (result case GitFailure(:final message)) throw StateError(message);
        _pendingInit = false;
      }
      final ws = await manager.open(path);
      await organizer.refresh();
      if (retry) {
        await retryWorkspaceReady(container, ws.location);
      } else {
        await container.read(workspaceReadyProvider(ws.location).future);
      }
      ops.tell(opId, label: 'Opened ${ws.location.displayName}');
      if (!initialize) ops.hush(opId);
      ops.finishSuccess(opId);
      if (awaited()) active.state = ws.location.id;
    } on Object catch (error) {
      if (mounted && folderMissing(error) && awaited()) {
        final known = ref.read(workspaceManagerProvider)
            .where((w) => w.location.path == path)
            .firstOrNull;
        if (known != null) {
          ops.finishFailure(opId, '$error', folder: path, quiet: true);
          setState(() => _busy = false);
          await showMissingFolder(context, known.location);
          return;
        }
      }
      if (mounted && lacksHistory(error)) unopened = error;
      ops.finishFailure(
        opId,
        '$error',
        folder: path,
        quiet: unopened != null,
      );
      if (mounted && unopened == null) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (unopened == null || !mounted) return;
    final choice = await askFolderWithoutHistory(
      context,
      path: path,
      error: unopened,
    );
    if (!mounted) return;
    switch (choice) {
      case StartHere():
        await _openPath(path, initialize: true);
      case AnotherFolder():
        await _openRepo();
      case OpenOuter(path: final outer):
        await _openPath(outer);
      case OpenFound(:final paths):
        // Its toast says how far it is.
        await ref.read(reposFolderProvider).open(paths);
      case null:
    }
  }
}

/// The first thing to do in the app, on its own so an effect can wrap it.
class OpenRepositoryButton extends StatelessWidget {
  const OpenRepositoryButton({required this.onPressed, super.key});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Magnetic(
    enabled: onPressed != null,
    child: AppButton.primary(
      icon: Icons.folder_open,
      label: 'Open repository',
      onPressed: onPressed,
    ),
  );
}

/// The known-repository catalog, shown beneath the actions so a returning user
/// can re-open a recent repo in one click instead of re-picking the folder.
class _RecentRepos extends StatelessWidget {
  const _RecentRepos({required this.recents, required this.onOpen});
  final List<Workspace> recents;
  final Future<void> Function(String) onOpen;

  static const double _width = 420;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(top: spacing.xxl),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _width),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(left: spacing.sm, bottom: spacing.xs),
              child: Text(
                'Recent',
                style: AppTypography.of(
                  context,
                ).bodyStrong.copyWith(color: palette.fg0),
              ),
            ),
            for (final w in recents.take(6))
              _RecentTile(
                workspace: w,
                onOpen: () => unawaited(onOpen(w.location.path)),
              ),
          ],
        ),
      ),
    );
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({required this.workspace, required this.onOpen});
  final Workspace workspace;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final loc = workspace.location;
    return AppInteractiveSurface(
      onTap: onOpen,
      semanticLabel: 'Open ${loc.displayName}, ${loc.path}',
      alignment: Alignment.centerLeft,
      padding: EdgeInsets.symmetric(
        horizontal: spacing.sm,
        vertical: spacing.xs,
      ),
      borderRadius: AppRadii.of(context).rowRadius,
      child: (context, _) => Row(
        children: [
          Icon(
            Icons.folder_outlined,
            size: spacing.regularIconSize,
            color: palette.fg2,
          ),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  loc.displayName,
                  overflow: TextOverflow.ellipsis,
                  style: typography.body.copyWith(color: palette.fg0),
                ),
                RepositoryPath(
                  loc.path,
                  style: typography.meta.copyWith(color: palette.fg2),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
