import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/diff_cap.dart';
import 'package:gitopen/application/diff/file_summary.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/image_diff_view.dart';
import 'package:gitopen/ui/common/truncated_diff_banner.dart';
import 'package:gitopen/ui/file_history/file_history_providers.dart';
import 'package:gitopen/ui/working_copy/diff_preview_pane.dart';

/// What changed from a version to the file on disk.
class ComparePane extends ConsumerStatefulWidget {
  const ComparePane({
    required this.repo,
    required this.version,
    required this.path,
    required this.scroll,
    super.key,
  });
  final RepoLocation repo;
  final FileVersion version;

  /// Of the file on disk.
  final String path;
  final ScrollController scroll;

  @override
  ConsumerState<ComparePane> createState() => _ComparePaneState();
}

class _ComparePaneState extends ConsumerState<ComparePane> {
  bool _full = false;

  @override
  Widget build(BuildContext context) {
    final provider = fileComparisonProvider((
      repo: widget.repo,
      version: widget.version,
      path: widget.path,
    ));
    return ref
        .watch(provider)
        .when(
          skipLoadingOnReload: true,
          loading: () => const AppLoadingState.detail(),
          error: (e, _) => AppErrorState(
            message: 'Could not compare the file',
            detail: '$e',
            onRetry: () => ref.invalidate(provider),
          ),
          data: (comparison) {
            if (!comparison.onDisk) {
              return const AppEmptyState(
                icon: Icons.insert_drive_file_outlined,
                title: 'The file is not on disk now',
                message: 'Bring this version back to have it again.',
              );
            }
            final diff = comparison.diff;
            if (diff == null) {
              return const AppEmptyState(
                icon: Icons.check,
                title: 'No difference',
                message: 'The file on disk is the same as this version.',
              );
            }
            final summary = fileSummary(diff);
            final shown = _full
                ? diff
                : capDiffResult(DiffResult(files: [diff])).files.single;
            final language = languageForPath(widget.path);
            return SelectionArea(
              child: ListView(
                controller: widget.scroll,
                padding: const EdgeInsets.all(8),
                children: [
                  DiffHeader(
                    path: widget.path,
                    fileDiff: shown,
                    showOptions: !diff.isBinary && summary == null,
                  ),
                  if (summary != null)
                    AppEmptyState(
                      icon: Icons.insert_drive_file_outlined,
                      title: summary,
                    )
                  else if (diff.isBinary && isImagePath(widget.path))
                    ImageDiffView(
                      repo: widget.repo,
                      oldPath: widget.version.path,
                      newPath: widget.path,
                      oldRevision: FileRevisionAtCommit(widget.version.sha),
                      newRevision: const FileRevisionWorkingTree(),
                    )
                  else if (diff.isBinary)
                    const AppEmptyState(
                      icon: Icons.insert_drive_file_outlined,
                      title: 'Binary files that differ',
                    )
                  else if (diff.hunks.isEmpty)
                    const AppEmptyState(
                      icon: Icons.check,
                      title: 'Same text',
                      message: 'Only the permissions of the file changed.',
                    ),
                  if (summary == null)
                    for (final hunk in shown.hunks)
                      HunkBlock(hunk: hunk, language: language),
                  if (summary == null && shown.truncated)
                    TruncatedDiffBanner(
                      onLoadFull: () => setState(() => _full = true),
                    ),
                ],
              ),
            );
          },
        );
  }
}
