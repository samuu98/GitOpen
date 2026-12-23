import 'dart:async';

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
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/common/file_kind_badge.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

/// Headline metadata for the details panel — author/committer/parents.
final _commitInfoProvider = FutureProvider.family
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
final _commitFullMessageProvider = FutureProvider.family
    .autoDispose<String?, ({RepoLocation repo, CommitSha sha})>((ref, key) {
      return ref
          .watch(gitReadOperationsProvider)
          .getCommitFullMessage(key.repo, key.sha);
    });

/// The files of a commit. Leaving the commit stops its git process.
final _commitFilesProvider = FutureProvider.family
    .autoDispose<List<FileDiff>, ({RepoLocation repo, CommitSha sha})>((
      ref,
      key,
    ) {
      final left = Completer<void>();
      ref.onDispose(left.complete);
      return ref
          .watch(gitReadOperationsProvider)
          .getCommitFiles(key.repo, key.sha, cancel: left.future);
    });

class CommitDetailsView extends ConsumerWidget {
  const CommitDetailsView({required this.repo, required this.sha, super.key});
  final RepoLocation repo;
  final CommitSha sha;

  static final _dateFmt = DateFormat('yyyy-MM-dd HH:mm');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = (repo: repo, sha: sha);
    final async = ref.watch(_commitInfoProvider(key));
    final messageAsync = ref.watch(_commitFullMessageProvider(key));
    final files = ref.watch(_commitFilesProvider(key));
    return async.when(
      // Keep the commit details visible during background reloads.
      skipLoadingOnReload: true,
      loading: () => const AppLoadingState.detail(),
      error: (e, _) => AppErrorState(
        message: 'Failed to load commit details',
        detail: '$e',
        onRetry: () => ref.invalidate(_commitInfoProvider(key)),
      ),
      data: (c) {
        if (c == null) {
          return const AppEmptyState(
            icon: Icons.commit,
            title: 'Commit not found',
          );
        }
        final fullMessage = messageAsync.value ?? c.summary;
        final (summary, body) = _splitMessage(fullMessage);
        final sameSignature = _sameSignature(c.author, c.committer);
        final head = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Hero(
              summary: summary,
              sha: c.sha,
              signatureStatus: c.signatureStatus,
            ),
            const SizedBox(height: 16),
            _PersonRow(
              role: 'authored',
              signature: c.author,
              date: _dateFmt.format(c.author.when.toLocal()),
            ),
            if (!sameSignature) ...[
              const SizedBox(height: 10),
              _PersonRow(
                role: 'committed',
                signature: c.committer,
                date: _dateFmt.format(c.committer.when.toLocal()),
              ),
            ],
            const SizedBox(height: 16),
            _ParentsRow(parents: c.parentShas, repo: repo),
            if (body.isNotEmpty) ...[
              const SizedBox(height: 16),
              _MessageBlock(body: body),
            ],
            const SizedBox(height: 16),
          ],
        );
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.all(20),
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(child: head),
                  _ChangedFiles(
                    repo: repo,
                    files: files,
                    onRetry: () => ref.invalidate(_commitFilesProvider(key)),
                  ),
                ],
              ),
            ),
          ],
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

/// The commit's changed files (kind + path + +/- counts) as a sliver, building
/// the rows in view only. Tapping a row switches to the Changes tab, which
/// reads the patch, and reveals that file.
class _ChangedFiles extends StatelessWidget {
  const _ChangedFiles({
    required this.repo,
    required this.files,
    required this.onRetry,
  });
  final RepoLocation repo;
  final AsyncValue<List<FileDiff>> files;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return files.when(
      skipLoadingOnReload: true,
      loading: () => const SliverToBoxAdapter(child: AppLoadingState.detail()),
      error: (e, _) => SliverToBoxAdapter(
        child: AppErrorState(
          message: 'Failed to load the changed files',
          detail: '$e',
          onRetry: onRetry,
        ),
      ),
      data: (files) => SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                files.isEmpty
                    ? 'No files changed'
                    : 'Files changed (${files.length})',
                style: TextStyle(
                  color: palette.fg2,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          if (files.isNotEmpty)
            SliverPrototypeExtentList.builder(
              prototypeItem: _ChangedFileRow(repo: repo, file: files.first),
              itemCount: files.length,
              itemBuilder: (context, i) =>
                  _ChangedFileRow(repo: repo, file: files[i]),
            ),
        ],
      ),
    );
  }
}

class _ChangedFileRow extends ConsumerWidget {
  const _ChangedFileRow({required this.repo, required this.file});
  final RepoLocation repo;
  final FileDiff file;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final label = file.oldPath != null && file.oldPath != file.path
        ? '${file.oldPath} → ${file.path}'
        : file.path;
    return AppInteractiveSurface(
      onTap: () {
        ref.read(bottomPanelTabProvider.notifier).state = 'changes';
        ref.read(revealFilePathProvider.notifier).state = file.path;
      },
      tooltip: 'Show $label in Changes',
      semanticLabel: 'Show $label in Changes',
      alignment: null,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: (context, visual) => Row(
        children: [
          FileKindBadge(kind: file.changeKind, compact: true),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: palette.fg0, fontSize: 12.5),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '+${file.linesAdded} -${file.linesDeleted}',
            style: TextStyle(
              color: palette.fg2,
              fontSize: 11,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({
    required this.summary,
    required this.sha,
    required this.signatureStatus,
  });
  final String summary;
  final CommitSha sha;
  final GpgSignatureStatus signatureStatus;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SelectableText(
            summary,
            style: TextStyle(
              color: palette.fg0,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ),
        const SizedBox(width: 12),
        _SignatureBadge(status: signatureStatus),
        const SizedBox(width: 8),
        _ShaPill(sha: sha),
      ],
    );
  }
}

class _SignatureBadge extends StatelessWidget {
  const _SignatureBadge({required this.status});
  final GpgSignatureStatus status;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final (icon, color, ground) = switch (status) {
      GpgSignatureStatus.good => (
        Icons.verified_user_outlined,
        palette.onAdded,
        palette.addedBg,
      ),
      GpgSignatureStatus.unsigned => (
        Icons.shield_outlined,
        palette.fg2,
        palette.bg3,
      ),
      GpgSignatureStatus.unknownValidity ||
      GpgSignatureStatus.expiredSignature ||
      GpgSignatureStatus.expiredKey ||
      GpgSignatureStatus.missingKey => (
        Icons.gpp_maybe_outlined,
        palette.accentWarn,
        palette.warnBg,
      ),
      GpgSignatureStatus.bad || GpgSignatureStatus.revokedKey => (
        Icons.gpp_bad_outlined,
        palette.accentErr,
        palette.removedBg,
      ),
    };
    return Tooltip(
      message: 'GPG: ${status.label}',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: ground,
          border: Border.all(color: color.withValues(alpha: 0.45)),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 4),
            Text(
              status.label,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShaPill extends StatefulWidget {
  const _ShaPill({required this.sha});
  final CommitSha sha;

  @override
  State<_ShaPill> createState() => _ShaPillState();
}

class _ShaPillState extends State<_ShaPill> {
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
    return AppInteractiveSurface(
      onTap: _copy,
      tooltip: _justCopied ? 'Copied!' : 'Copy full SHA',
      semanticLabel: 'Copy full SHA',
      alignment: null,
      baseColor: palette.bg2,
      borderColor: palette.border,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: (context, visual) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _justCopied ? Icons.check : Icons.tag,
            size: 11,
            color: _justCopied ? palette.accentCurrent : palette.fg2,
          ),
          const SizedBox(width: 4),
          Text(
            widget.sha.short(),
            style: AppTypography.of(
              context,
            ).monoSmall.copyWith(color: palette.fg0),
          ),
        ],
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.role,
    required this.signature,
    required this.date,
  });
  final String role;
  final CommitSignature signature;
  final String date;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      children: [
        AuthorAvatar(name: signature.name, email: signature.email, size: 28),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      signature.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.fg0,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    role,
                    style: TextStyle(
                      color: palette.fg2,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 1),
              SelectableText(
                signature.email,
                style: TextStyle(color: palette.fg2, fontSize: 11),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          date,
          style: TextStyle(
            color: palette.fg2,
            fontSize: 11.5,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _ParentsRow extends ConsumerWidget {
  const _ParentsRow({required this.parents, required this.repo});
  final List<CommitSha> parents;
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    if (parents.isEmpty) {
      return Row(
        children: [
          const _Label('Parents'),
          Text(
            '(root commit)',
            style: TextStyle(
              color: palette.fg2,
              fontSize: 12,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        _Label(parents.length == 1 ? 'Parent' : 'Parents'),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final p in parents) _ParentPill(sha: p, ref: ref),
            ],
          ),
        ),
      ],
    );
  }
}

class _ParentPill extends StatefulWidget {
  const _ParentPill({required this.sha, required this.ref});
  final CommitSha sha;
  final WidgetRef ref;

  @override
  State<_ParentPill> createState() => _ParentPillState();
}

class _ParentPillState extends State<_ParentPill> {
  void _reveal() {
    widget.ref.read(mainViewProvider.notifier).state = MainView.graph;
    widget.ref.read(selectedCommitShaProvider.notifier).state = widget.sha;
    widget.ref.read(scrollRequestProvider.notifier).state = widget.sha;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppInteractiveSurface(
      onTap: _reveal,
      tooltip: 'Show parent ${widget.sha.short()} in graph',
      semanticLabel: 'Show parent ${widget.sha.short()} in graph',
      alignment: null,
      baseColor: palette.bg2,
      borderColor: palette.border,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: (context, visual) => Text(
        widget.sha.short(),
        style: AppTypography.of(
          context,
        ).monoSmall.copyWith(color: palette.accentRemote),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SizedBox(
      width: 72,
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: palette.fg2,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _MessageBlock extends StatelessWidget {
  const _MessageBlock({required this.body});
  final String body;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: SelectableText(
        body,
        style: AppTypography.of(context).body.copyWith(
          color: palette.fg2,
          height: 1.55,
        ),
      ),
    );
  }
}
