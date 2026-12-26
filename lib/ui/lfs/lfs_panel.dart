import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git_lfs/git_lfs_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/lfs/lfs_actions_controller.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Git LFS daily-driver view: install state, tracked patterns, stored
/// files, and the fetch/pull/push sync actions.
class LfsPanel extends ConsumerWidget {
  const LfsPanel({required this.repo, super.key});

  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final statusAsync = ref.watch(gitLfsStatusProvider(repo));
    return statusAsync.when(
      loading: () => const AppLoadingState.detail(),
      error: (e, _) => AppErrorState(
        message: 'Could not load Git LFS',
        detail: '$e',
        onRetry: () => ref.invalidate(gitLfsStatusProvider(repo)),
      ),
      data: (status) {
        if (!status.isInstalled) {
          return const _LfsNotInstalled();
        }
        if (!status.isRepoConfigured) {
          return _LfsSetup(repo: repo, status: status);
        }
        return _LfsReady(repo: repo, status: status);
      },
    );
  }
}

class _LfsError extends StatelessWidget {
  const _LfsError({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return AppErrorState(
      message: 'Could not load Git LFS',
      detail: message,
      onRetry: onRetry,
    );
  }
}

class _LfsNotInstalled extends StatelessWidget {
  const _LfsNotInstalled();

  @override
  Widget build(BuildContext context) {
    return const AppEmptyState(
      icon: Icons.storage_outlined,
      title: 'Git LFS is not installed',
      message: 'Install git-lfs from git-lfs.com, then reopen this view.',
    );
  }
}

class _LfsSetup extends ConsumerWidget {
  const _LfsSetup({required this.repo, required this.status});
  final RepoLocation repo;
  final GitLfsStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(lfsSyncBusyProvider(repo));
    if (busy) return const AppLoadingState.detail();
    return AppEmptyState(
      icon: Icons.download_done,
      title: 'Git LFS is available',
      message:
          'Git LFS ${status.version ?? ''} is available but not set up in '
          'this repository.',
      actionIcon: Icons.download_done,
      actionLabel: 'Install in repo',
      onAction: () =>
          ref.read(lfsActionsControllerProvider).installLocal(context, repo),
    );
  }
}

class _LfsReady extends ConsumerWidget {
  const _LfsReady({required this.repo, required this.status});
  final RepoLocation repo;
  final GitLfsStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final controller = ref.read(lfsActionsControllerProvider);
    final busy = ref.watch(lfsSyncBusyProvider(repo));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: palette.bg2,
          padding: EdgeInsets.symmetric(
            horizontal: spacing.sm,
            vertical: spacing.xs,
          ),
          child: Row(
            children: [
              Icon(
                Icons.storage_outlined,
                size: spacing.regularIconSize,
                color: palette.fg2,
              ),
              SizedBox(width: spacing.xs),
              Text(
                'Git LFS ${status.version ?? ''}',
                style: typography.bodyStrong.copyWith(color: palette.fg2),
              ),
              const Spacer(),
              _ActionButton(
                label: 'Fetch',
                icon: Icons.cloud_download_outlined,
                onPressed: busy ? null : () => controller.fetch(context, repo),
              ),
              SizedBox(width: spacing.xxs),
              _ActionButton(
                label: 'Pull',
                icon: Icons.south,
                onPressed: busy ? null : () => controller.pull(context, repo),
              ),
              SizedBox(width: spacing.xxs),
              _ActionButton(
                label: 'Push',
                icon: Icons.north,
                onPressed: busy ? null : () => controller.push(context, repo),
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _TrackedPatternsSection(repo: repo)),
              VerticalDivider(width: 1, color: palette.border),
              Expanded(flex: 2, child: _LfsFilesSection(repo: repo)),
            ],
          ),
        ),
      ],
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return AppButton.secondary(
      icon: icon,
      label: label,
      compact: true,
      onPressed: onPressed,
    );
  }
}

class _TrackedPatternsSection extends ConsumerWidget {
  const _TrackedPatternsSection({required this.repo});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final patternsAsync = ref.watch(gitLfsTrackedPatternsProvider(repo));
    final busy = ref.watch(lfsSyncBusyProvider(repo));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            spacing.sm,
            spacing.sm,
            spacing.xs,
            spacing.xxs,
          ),
          child: Row(
            children: [
              Text(
                'Tracked patterns',
                style: typography.bodyStrong.copyWith(color: palette.fg2),
              ),
              const Spacer(),
              AppIconButton(
                icon: Icons.add,
                tooltip: 'Add pattern',
                onPressed: busy ? null : () => _addPattern(context, ref),
              ),
            ],
          ),
        ),
        Expanded(
          child: patternsAsync.when(
            loading: () => const AppLoadingState.list(rows: 5),
            error: (e, _) => _LfsError(
              message: errorSentence(e),
              onRetry: () =>
                  ref.invalidate(gitLfsTrackedPatternsProvider(repo)),
            ),
            data: (patterns) => patterns.isEmpty
                ? const AppEmptyState(
                    icon: Icons.label_off_outlined,
                    title: 'No tracked patterns',
                    message: 'Track a file pattern to store it with Git LFS.',
                  )
                : ListView.builder(
                    itemCount: patterns.length,
                    itemBuilder: (context, i) =>
                        _PatternRow(repo: repo, pattern: patterns[i]),
                  ),
          ),
        ),
      ],
    );
  }

  Future<void> _addPattern(BuildContext context, WidgetRef ref) async {
    final pattern = await showDialog<String>(
      context: context,
      builder: (context) => const _AddPatternDialog(),
    );
    if (pattern == null || pattern.isEmpty || !context.mounted) return;
    await ref.read(lfsActionsControllerProvider).track(context, repo, pattern);
  }
}

class _AddPatternDialog extends StatefulWidget {
  const _AddPatternDialog();

  @override
  State<_AddPatternDialog> createState() => _AddPatternDialogState();
}

class _AddPatternDialogState extends State<_AddPatternDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: 'Track pattern with Git LFS',
      content: TextField(
        key: const Key('lfs-pattern-input'),
        controller: _controller,
        autofocus: true,
        style: AppTypography.of(context).mono.copyWith(
          color: AppPalette.of(context).fg0,
        ),
        decoration: appInputDecoration(
          context,
          label: 'Pattern',
          hint: '*.psd',
        ),
        onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.of(context).pop(),
        ),
        AppButton.primary(
          label: 'Track',
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
        ),
      ],
    );
  }
}

class _PatternRow extends ConsumerWidget {
  const _PatternRow({required this.repo, required this.pattern});
  final RepoLocation repo;
  final GitLfsTrackedPattern pattern;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final busy = ref.watch(lfsSyncBusyProvider(repo));
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: spacing.sm,
        vertical: spacing.xxs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Tooltip(
              message: pattern.attributes,
              child: Text(
                pattern.pattern,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.of(
                  context,
                ).mono.copyWith(color: palette.fg0),
              ),
            ),
          ),
          AppIconButton(
            icon: Icons.close,
            tooltip: 'Untrack ${pattern.pattern}',
            onPressed: busy
                ? null
                : () => ref
                      .read(lfsActionsControllerProvider)
                      .untrack(context, repo, pattern.pattern),
          ),
        ],
      ),
    );
  }
}

class _LfsFilesSection extends ConsumerWidget {
  const _LfsFilesSection({required this.repo});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final filesAsync = ref.watch(gitLfsFilesProvider(repo));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            spacing.sm,
            spacing.sm,
            spacing.sm,
            spacing.xxs,
          ),
          child: Container(
            // As tall as the heading beside it, which has a button.
            height: spacing.compactControlHeight,
            alignment: Alignment.centerLeft,
            child: Text(
              'LFS files',
              style: typography.bodyStrong.copyWith(color: palette.fg2),
            ),
          ),
        ),
        Expanded(
          child: filesAsync.when(
            loading: () => const AppLoadingState.list(rows: 5),
            error: (e, _) => _LfsError(
              message: errorSentence(e),
              onRetry: () => ref.invalidate(gitLfsFilesProvider(repo)),
            ),
            data: (files) => files.isEmpty
                ? const AppEmptyState(
                    icon: Icons.folder_off_outlined,
                    title: 'No LFS files in this repository',
                    message:
                        'Files matching tracked patterns will appear here.',
                  )
                : ListView.builder(
                    itemCount: files.length,
                    itemBuilder: (context, i) => _FileRow(file: files[i]),
                  ),
          ),
        ),
      ],
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.file});
  final GitLfsFile file;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: spacing.sm,
        vertical: spacing.xxs,
      ),
      child: Row(
        children: [
          Icon(
            Icons.insert_drive_file_outlined,
            size: spacing.compactIconSize,
            color: palette.fg3,
          ),
          SizedBox(width: spacing.xs),
          Expanded(
            child: Tooltip(
              message: file.oid,
              child: Text(
                file.path,
                overflow: TextOverflow.ellipsis,
                style: typography.body.copyWith(color: palette.fg0),
              ),
            ),
          ),
          SizedBox(width: spacing.sm),
          Text(
            file.sizeLabel,
            style: typography.meta.copyWith(color: palette.fg2),
          ),
        ],
      ),
    );
  }
}
