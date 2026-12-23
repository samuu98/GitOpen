import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/image_diff_view.dart';
import 'package:gitopen/ui/common/truncated_diff_banner.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

// ---------------------------------------------------------------------------
// Diff preview pane — renders the selected file's diff.
// ---------------------------------------------------------------------------

/// Uncapped single-file working-copy diff for "Load full diff".
final _fullWorkingFileProvider = FutureProvider.family
    .autoDispose<FileDiff?, ({RepoLocation repo, String path, bool staged})>((
      ref,
      key,
    ) async {
      final git = ref.watch(gitReadOperationsProvider);
      final spec = key.staged
          ? const DiffSpecIndexVsHead()
          : const DiffSpecWorkingTreeVsIndex();
      await ref.watch(repoStatusProvider(key.repo).future);
      final result = await git.getDiffForFile(key.repo, spec, key.path);
      return result.files.isEmpty ? null : result.files.first;
    });

class DiffPreviewPane extends ConsumerStatefulWidget {
  const DiffPreviewPane({required this.repo, super.key});
  final RepoLocation repo;

  @override
  ConsumerState<DiffPreviewPane> createState() => _DiffPreviewPaneState();
}

class _DiffPreviewPaneState extends ConsumerState<DiffPreviewPane> {
  /// Selection (path, staged) the user expanded past the truncation cap.
  ({String path, bool staged})? _fullFor;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final repo = widget.repo;
    final sel = ref.watch(selectedFileProvider);
    if (sel == null) {
      return const AppEmptyState(
        icon: Icons.description_outlined,
        title: 'Select a file to preview changes',
      );
    }
    final provider = sel.staged
        ? stagedFileDiffProvider((repo, sel.path))
        : unstagedFileDiffProvider((repo, sel.path));
    final async = ref.watch(provider);
    return ColoredBox(
      color: palette.bg1,
      child: async.when(
        // Keep the current diff visible during background reloads.
        skipLoadingOnReload: true,
        loading: () => const AppLoadingState.detail(),
        error: (e, _) => AppErrorState(
          message: 'Could not load diff',
          detail: '$e',
          onRetry: () => ref.invalidate(provider),
        ),
        data: (fileDiff) {
          if (fileDiff == null) {
            return const AppEmptyState(
              icon: Icons.description_outlined,
              title: 'No diff available',
              message: 'This file is untracked or unchanged.',
            );
          }
          if (fileDiff.isBinary) {
            if (isImagePath(sel.path)) {
              return ListView(
                padding: const EdgeInsets.all(8),
                children: [
                  DiffHeader(path: sel.path, fileDiff: fileDiff),
                  ImageDiffView(
                    repo: repo,
                    oldPath: fileDiff.oldPath ?? sel.path,
                    newPath: sel.path,
                    oldRevision: sel.staged
                        ? const FileRevisionHead()
                        : const FileRevisionIndex(),
                    newRevision: sel.staged
                        ? const FileRevisionIndex()
                        : const FileRevisionWorkingTree(),
                  ),
                ],
              );
            }
            // Still show the header (full path on hover) so a binary file
            // looks like any other selection, not an empty pane.
            return ListView(
              padding: const EdgeInsets.all(8),
              children: [
                DiffHeader(
                  path: sel.path,
                  fileDiff: fileDiff,
                  showOptions: false,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      'Binary file (no preview)',
                      style: TextStyle(
                        color: palette.fg2,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ),
              ],
            );
          }
          final wantFull =
              _fullFor != null &&
              _fullFor == (path: sel.path, staged: sel.staged);
          final full = wantFull
              ? ref.watch(
                  _fullWorkingFileProvider((
                    repo: repo,
                    path: sel.path,
                    staged: sel.staged,
                  )),
                )
              : null;
          final shown = full?.value ?? fileDiff;
          final language = languageForPath(sel.path);
          return SelectionArea(
            // Selectable like normal text; chrome (header, hunk headers,
            // gutters, +/- prefix) is excluded via SelectionContainer.disabled.
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: [
                DiffHeader(path: sel.path, fileDiff: shown),
                for (final h in shown.hunks)
                  HunkBlock(hunk: h, language: language),
                if (full != null && full.isLoading)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
                if (shown.truncated && !wantFull)
                  TruncatedDiffBanner(
                    onLoadFull: () => setState(
                      () => _fullFor = (path: sel.path, staged: sel.staged),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class DiffHeader extends StatelessWidget {
  const DiffHeader({
    required this.path,
    required this.fileDiff,
    this.showOptions = true,
    super.key,
  });
  final String path;
  final FileDiff fileDiff;

  /// When false (binary files), hides the +/- counts and the word/split-diff
  /// toggles, which are meaningless without a textual diff.
  final bool showOptions;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    // Header is chrome — excluded from text selection.
    return SelectionContainer.disabled(
      child: Container(
        decoration: BoxDecoration(
          color: palette.bg3,
          border: Border.all(color: palette.border),
          borderRadius: BorderRadius.circular(4),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        margin: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: path,
                waitDuration: const Duration(milliseconds: 500),
                child: Text(
                  path,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.fg0, fontSize: 12),
                ),
              ),
            ),
            if (showOptions) ...[
              Text(
                '+${fileDiff.linesAdded} -${fileDiff.linesDeleted}',
                style: TextStyle(color: palette.fg2, fontSize: 11),
              ),
              const SizedBox(width: 8),
              const WordDiffToggle(),
              const SizedBox(width: 4),
              const SplitDiffToggle(),
            ],
          ],
        ),
      ),
    );
  }
}

class HunkBlock extends StatelessWidget {
  const HunkBlock({required this.hunk, this.language, super.key});
  final DiffHunk hunk;
  final String? language;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: palette.bg2,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: SelectionContainer.disabled(
              child: Text(
                hunk.header,
                style: AppTypography.of(context).monoSmall.copyWith(
                  color: palette.fg2,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ),
          HunkLines(
            lines: hunk.lines,
            language: language,
            gutterWidth: 34,
            prefixWidth: 12,
          ),
        ],
      ),
    );
  }
}
