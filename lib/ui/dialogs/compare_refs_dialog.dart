import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/image_diff_view.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/diff_preview_pane.dart'
    show DiffHeader, HunkBlock;
import 'package:intl/intl.dart';

typedef _Key = ({RepoLocation repo, CommitSha from, CommitSha to});

final _divergenceProvider = FutureProvider.family
    .autoDispose<({int left, int right}), _Key>(
      (ref, key) => ref
          .watch(gitReadOperationsProvider)
          .countDivergence(key.repo, key.from, key.to),
    );

/// Commits reachable only from `from` (left list). Capped at 100.
final _onlyFromProvider = FutureProvider.family
    .autoDispose<List<CommitInfo>, _Key>(
      (ref, key) => ref
          .watch(gitReadOperationsProvider)
          .getCommits(
            key.repo,
            CommitQuery(
              refSpec: '${key.to.value}..${key.from.value}',
              take: 100,
            ),
          )
          .toList(),
    );

/// Commits reachable only from `to` (right list). Capped at 100.
final _onlyToProvider = FutureProvider.family
    .autoDispose<List<CommitInfo>, _Key>(
      (ref, key) => ref
          .watch(gitReadOperationsProvider)
          .getCommits(
            key.repo,
            CommitQuery(
              refSpec: '${key.from.value}..${key.to.value}',
              take: 100,
            ),
          )
          .toList(),
    );

final _compareDiffProvider = FutureProvider.family
    .autoDispose<DiffResult, _Key>(
      (ref, key) => ref
          .watch(gitReadOperationsProvider)
          .getDiff(key.repo, DiffSpecCommitVsCommit(key.from, key.to)),
    );

/// One side of a comparison: a branch or a commit.
typedef CompareEnd = ({String name, CommitSha sha});

/// Comparison of two branches or commits: divergence counts, the two
/// unique-commit lists and the combined `from..to` diff.
class CompareRefsDialog extends ConsumerWidget {
  const CompareRefsDialog({
    required this.repo,
    required this.from,
    required this.to,
    this.subtitle,
    super.key,
  });
  final RepoLocation repo;
  final CompareEnd from;
  final CompareEnd to;
  final String? subtitle;

  static const double _height = 560;
  static const double _commitsHeight = 200;

  /// Both branches must have a [Branch.tipSha]; callers guard.
  static Future<void> show(
    BuildContext context, {
    required RepoLocation repo,
    required Branch from,
    required Branch to,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => CompareRefsDialog(
        repo: repo,
        from: (name: from.name, sha: from.tipSha!),
        to: (name: to.name, sha: to.tipSha!),
      ),
    );
  }

  /// Compares the project at [commit] with what it is now, at [head].
  static Future<void> showWithNow(
    BuildContext context, {
    required RepoLocation repo,
    required CommitInfo commit,
    required HistoryState head,
  }) {
    final now = head.branch?.replaceFirst('refs/heads/', '') ?? 'HEAD';
    return showDialog<void>(
      context: context,
      builder: (_) => CompareRefsDialog(
        repo: repo,
        from: (name: commit.sha.short(), sha: commit.sha),
        to: (name: now, sha: head.head),
        subtitle:
            'The whole project from “${commit.summary}” to the last commit of '
            '$now',
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final key = (repo: repo, from: from.sha, to: to.sha);
    final divergence = ref.watch(_divergenceProvider(key));
    return AppDialog(
      title: 'Compare ${from.name} with ${to.name}',
      subtitle: subtitle,
      width: AppDialog.widest,
      content: SizedBox(
        height: _height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: _commitsHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _CommitListColumn(
                      title:
                          'Only on ${from.name} '
                          '(${divergence.value?.left ?? '…'})',
                      provider: _onlyFromProvider(key),
                    ),
                  ),
                  SizedBox(width: spacing.md),
                  Expanded(
                    child: _CommitListColumn(
                      title:
                          'Only on ${to.name} '
                          '(${divergence.value?.right ?? '…'})',
                      provider: _onlyToProvider(key),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: spacing.sm),
            Text(
              'Changes from ${from.name} to ${to.name}',
              style: typography.bodyStrong.copyWith(color: palette.fg0),
            ),
            SizedBox(height: spacing.xs),
            Expanded(child: _CompareDiff(diffKey: key)),
          ],
        ),
      ),
      actions: [
        AppButton.secondary(
          label: 'Close',
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }
}

class _CommitListColumn extends ConsumerWidget {
  const _CommitListColumn({required this.title, required this.provider});
  final String title;
  final FutureProvider<List<CommitInfo>> provider;

  static final DateFormat _dateFmt = DateFormat('yyyy-MM-dd');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final async = ref.watch(provider);
    return Container(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border.all(color: palette.border),
        borderRadius: AppRadii.of(context).controlRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: spacing.sm,
              vertical: spacing.xs,
            ),
            decoration: BoxDecoration(
              color: palette.bg3,
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Text(
              title,
              style: typography.bodyStrong.copyWith(color: palette.fg2),
            ),
          ),
          Expanded(
            child: async.when(
              loading: () => const AppLoadingState.detail(),
              error: (e, _) => AppErrorState(
                message: 'Could not read the commits',
                detail: '$e',
                onRetry: () => ref.invalidate(provider),
              ),
              data: (commits) => commits.isEmpty
                  ? Center(
                      child: Text(
                        'No commits only here',
                        style: typography.body.copyWith(color: palette.fg2),
                      ),
                    )
                  : ListView.builder(
                      itemCount: commits.length,
                      itemBuilder: (_, i) {
                        final c = commits[i];
                        return Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: spacing.sm,
                            vertical: spacing.xxs,
                          ),
                          child: Row(
                            children: [
                              Text(
                                c.sha.short(),
                                style: AppTypography.of(context).monoSmall
                                    .copyWith(color: palette.accentRemote),
                              ),
                              SizedBox(width: spacing.sm),
                              Expanded(
                                child: Text(
                                  c.summary,
                                  overflow: TextOverflow.ellipsis,
                                  style: typography.meta.copyWith(
                                    color: palette.fg0,
                                  ),
                                ),
                              ),
                              SizedBox(width: spacing.sm),
                              Text(
                                _dateFmt.format(c.author.when.toLocal()),
                                style: typography.caption.copyWith(
                                  color: palette.fg2,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompareDiff extends ConsumerWidget {
  const _CompareDiff({required this.diffKey});
  final _Key diffKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final async = ref.watch(_compareDiffProvider(diffKey));
    return async.when(
      loading: () => const AppLoadingState.detail(),
      error: (e, _) => AppErrorState(
        message: 'Could not read the changes',
        detail: '$e',
        onRetry: () => ref.invalidate(_compareDiffProvider(diffKey)),
      ),
      data: (d) => d.files.isEmpty
          ? Center(
              child: Text(
                'No changes between the two',
                style: typography.body.copyWith(color: palette.fg2),
              ),
            )
          : ListView(
              children: [
                for (final f in d.files) ...[
                  DiffHeader(path: f.path, fileDiff: f),
                  if (f.isBinary)
                    isImagePath(f.path)
                        ? ImageDiffView(
                            repo: diffKey.repo,
                            oldPath: f.oldPath ?? f.path,
                            newPath: f.path,
                            oldRevision: FileRevisionAtCommit(diffKey.from),
                            newRevision: FileRevisionAtCommit(diffKey.to),
                          )
                        : Padding(
                            padding: EdgeInsets.all(spacing.md),
                            child: Text(
                              'Binary file (no preview)',
                              style: typography.body.copyWith(
                                color: palette.fg2,
                              ),
                            ),
                          )
                  else
                    for (final h in f.hunks)
                      HunkBlock(hunk: h, language: languageForPath(f.path)),
                ],
              ],
            ),
    );
  }
}
