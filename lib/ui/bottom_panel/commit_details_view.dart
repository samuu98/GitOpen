import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/commits/gpg_signature_status.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/keyboard_scroll.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

/// Headline metadata for the details panel — author/committer/parents.
final commitDetailsProvider = FutureProvider.family
    .autoDispose<CommitInfo?, ({RepoLocation repo, CommitSha sha})>((
      ref,
      key,
    ) async {
      final git = ref.watch(gitReadOperationsProvider);
      // verifySignature: this panel shows the GPG signature badge, and it is
      // a single commit — verifying one signature is cheap (unlike the graph,
      // which would verify hundreds).
      final commits = await git
          .getCommits(
            key.repo,
            CommitQuery(
              refSpec: key.sha.value,
              take: 1,
              verifySignature: true,
            ),
          )
          .toList();
      return commits.isEmpty ? null : commits.first;
    });

/// Full commit body, fetched separately so the bulk graph load doesn't pay
/// for it.  Cached per (repo, sha) and disposed when the details view
/// stops watching this commit.
final commitFullMessageProvider = FutureProvider.family
    .autoDispose<String?, ({RepoLocation repo, CommitSha sha})>((ref, key) {
      return ref
          .watch(gitReadOperationsProvider)
          .getCommitFullMessage(key.repo, key.sha);
    });

/// What a commit says: its message and who made it, when and from what.
class CommitDetailsView extends ConsumerStatefulWidget {
  const CommitDetailsView({
    required this.repo,
    required this.commit,
    required this.passingBy,
    this.titleCut = true,
    super.key,
  });
  final RepoLocation repo;
  final CommitInfo commit;
  final bool passingBy;
  final bool titleCut;

  static final _dateFmt = DateFormat('yyyy-MM-dd HH:mm');

  /// Height with a message of one line and all the data on another.
  static double shortHeight(BuildContext context, {required bool title}) =>
      AppSpacing.of(context).panel.vertical +
      (title
          ? DiffMetrics.heightOf(context, AppTypography.of(context).title) +
                AppSpacing.of(context).xs
          : 0) +
      _dataHeight(context);

  /// Height of a line of the data, with the avatar in it.
  static double _dataHeight(BuildContext context) => math.max(
    18,
    DiffMetrics.heightOf(context, AppTypography.of(context).meta) +
        AppSpacing.of(context).xxs,
  );

  @override
  ConsumerState<CommitDetailsView> createState() => _CommitDetailsViewState();
}

class _CommitDetailsViewState extends ConsumerState<CommitDetailsView> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = (repo: widget.repo, sha: widget.commit.sha);
    final message = widget.passingBy
        ? null
        : ref.watch(commitFullMessageProvider(key)).value;
    final details = widget.passingBy
        ? null
        : ref.watch(commitDetailsProvider(key));
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return (details == null || details.isLoading && !details.hasValue
            ? AsyncData<CommitInfo?>(widget.commit)
            : details)
        .when(
          // Keep the commit details visible during background reloads.
          skipLoadingOnReload: true,
          loading: () => const SizedBox.shrink(),
          error: (e, _) => AppErrorState(
            message: 'Failed to load commit details',
            detail: '$e',
            onRetry: () => ref.invalidate(commitDetailsProvider(key)),
          ),
          data: (c) {
            if (c == null) {
              return const AppEmptyState(
                icon: Icons.commit,
                title: 'Commit not found',
              );
            }
            final (summary, body) = _splitMessage(
              message ?? c.summary,
            );
            return KeyboardScroll(
              controller: _scroll,
              builder: (context, focusNode) => SelectionArea(
                focusNode: focusNode,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: spacing.panel,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.titleCut || body.isNotEmpty) ...[
                        Text(
                          summary,
                          style: typography.title.copyWith(color: palette.fg0),
                        ),
                        SizedBox(height: spacing.xs),
                      ],
                      Wrap(
                        spacing: spacing.lg,
                        runSpacing: spacing.xxs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _Person(
                            signature: c.author,
                            date: CommitDetailsView._dateFmt.format(
                              c.author.when.toLocal(),
                            ),
                          ),
                          if (!_sameSignature(c.author, c.committer))
                            _Person(
                              role: 'Committed by',
                              signature: c.committer,
                              date: CommitDetailsView._dateFmt.format(
                                c.committer.when.toLocal(),
                              ),
                            ),
                          SelectionContainer.disabled(
                            child: _Parents(
                              repo: widget.repo,
                              parents: c.parentShas,
                            ),
                          ),
                          SelectionContainer.disabled(
                            child: _CopySha(sha: c.sha),
                          ),
                          if (details?.hasValue ?? false)
                            SelectionContainer.disabled(
                              child: _Signature(status: c.signatureStatus),
                            ),
                        ],
                      ),
                      if (body.isNotEmpty) ...[
                        SizedBox(height: spacing.sm),
                        Text(
                          body,
                          style: typography.body.copyWith(color: palette.fg0),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
  }
}

bool _sameSignature(CommitSignature a, CommitSignature b) =>
    a.name == b.name && a.email == b.email;

(String summary, String body) _splitMessage(String message) {
  final trimmed = message.trim();
  final nl = trimmed.indexOf('\n');
  if (nl < 0) return (trimmed, '');
  return (trimmed.substring(0, nl).trim(), trimmed.substring(nl + 1).trim());
}

class _Signature extends StatelessWidget {
  const _Signature({required this.status});
  final GpgSignatureStatus status;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final (icon, color) = switch (status) {
      GpgSignatureStatus.good => (
        Icons.verified_user_outlined,
        palette.onAdded,
      ),
      GpgSignatureStatus.unsigned => (Icons.shield_outlined, palette.fg2),
      GpgSignatureStatus.unknownValidity ||
      GpgSignatureStatus.expiredSignature ||
      GpgSignatureStatus.expiredKey ||
      GpgSignatureStatus.missingKey => (
        Icons.gpp_maybe_outlined,
        palette.accentWarn,
      ),
      GpgSignatureStatus.bad || GpgSignatureStatus.revokedKey => (
        Icons.gpp_bad_outlined,
        palette.accentErr,
      ),
    };
    return Tooltip(
      message: 'GPG: ${status.label}',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: spacing.compactIconSize, color: color),
          SizedBox(width: spacing.xxs),
          Text(
            status.label,
            style: AppTypography.of(context).meta.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

class _CopySha extends StatefulWidget {
  const _CopySha({required this.sha});
  final CommitSha sha;

  @override
  State<_CopySha> createState() => _CopyShaState();
}

class _CopyShaState extends State<_CopySha> {
  bool _justCopied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.sha.value));
    if (!mounted) return;
    setState(() => _justCopied = true);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    setState(() => _justCopied = false);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return _LinkSurface(
      onTap: _copy,
      tooltip: _justCopied ? 'Copied!' : 'Copy full SHA',
      semanticLabel: 'Copy full SHA',
      children: [
        Text(
          widget.sha.short(),
          style: AppTypography.of(
            context,
          ).monoSmall.copyWith(color: palette.fg0),
        ),
        SizedBox(width: spacing.xxs),
        Icon(
          _justCopied ? Icons.check : Icons.copy,
          size: spacing.compactIconSize,
          color: _justCopied ? palette.accentCurrent : palette.fg2,
        ),
      ],
    );
  }
}

class _Person extends StatelessWidget {
  const _Person({required this.signature, required this.date, this.role});
  final String? role;
  final CommitSignature signature;
  final String date;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final meta = AppTypography.of(context).meta;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AuthorAvatar(name: signature.name, email: signature.email),
        SizedBox(width: spacing.xs),
        Flexible(
          child: Text.rich(
            TextSpan(
              style: meta.copyWith(color: palette.fg2),
              children: [
                if (role case final role?) TextSpan(text: '$role '),
                TextSpan(
                  text: signature.name,
                  style: TextStyle(color: palette.fg0),
                ),
                TextSpan(text: '  ${signature.email}  $date'),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Parents extends ConsumerWidget {
  const _Parents({required this.repo, required this.parents});
  final RepoLocation repo;
  final List<CommitSha> parents;

  void _reveal(WidgetRef ref, CommitSha sha) {
    ref.read(mainViewProvider.notifier).state = MainView.graph;
    ref.read(selectedCommitShaProvider.notifier).state = sha;
    ref.read(scrollRequestProvider.notifier).show(repo.id, sha);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final label = typography.meta.copyWith(color: palette.fg2);
    if (parents.isEmpty) return Text('Root commit', style: label);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(parents.length == 1 ? 'Parent' : 'Parents', style: label),
        for (final sha in parents)
          _LinkSurface(
            onTap: () => _reveal(ref, sha),
            tooltip: 'Show parent ${sha.short()} in graph',
            semanticLabel: 'Show parent ${sha.short()} in graph',
            children: [
              Text(
                sha.short(),
                style: typography.monoSmall.copyWith(
                  color: palette.accentRemote,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// A piece of the data that does something: it shows it under the pointer.
class _LinkSurface extends StatelessWidget {
  const _LinkSurface({
    required this.onTap,
    required this.tooltip,
    required this.semanticLabel,
    required this.children,
  });
  final VoidCallback onTap;
  final String tooltip;
  final String semanticLabel;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return AppInteractiveSurface(
      onTap: onTap,
      tooltip: tooltip,
      semanticLabel: semanticLabel,
      alignment: null,
      hoverColor: AppPalette.of(context).bg3,
      borderRadius: AppRadii.of(context).signRadius,
      height: CommitDetailsView._dataHeight(context),
      padding: EdgeInsets.symmetric(horizontal: spacing.xxs),
      child: (context, visual) =>
          Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}
