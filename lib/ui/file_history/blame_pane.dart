import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/file_history/file_history_providers.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The code of a version with the commit and the author of each line.
class BlamePane extends ConsumerWidget {
  const BlamePane({
    required this.repo,
    required this.version,
    required this.scroll,
    super.key,
  });
  final RepoLocation repo;
  final FileVersion version;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = fileBlameProvider((repo: repo, version: version));
    return ref
        .watch(provider)
        .when(
          loading: () => const AppLoadingState.list(rows: 8),
          error: (e, _) => AppErrorState(
            message: 'Could not load blame',
            detail: '$e',
            onRetry: () => ref.invalidate(provider),
          ),
          data: (lines) {
            if (lines.isEmpty) {
              return const AppEmptyState(
                icon: Icons.notes_outlined,
                title: 'Nothing to blame',
              );
            }
            return ListView.builder(
              controller: scroll,
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: lines.length,
              itemBuilder: (_, i) => _BlameRow(line: lines[i]),
            );
          },
        );
  }
}

class _BlameRow extends StatelessWidget {
  const _BlameRow({required this.line});
  final BlameLine line;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tooltip(
            message: '${line.sha.value}\n${line.authorName}',
            child: SizedBox(
              width: 150,
              child: Row(
                children: [
                  Text(
                    line.sha.short(),
                    style: typography.monoSmall.copyWith(
                      color: palette.accentRemote,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      line.authorName,
                      overflow: TextOverflow.ellipsis,
                      style: typography.caption.copyWith(color: palette.fg2),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 36,
            child: Text(
              '${line.lineNumber}',
              textAlign: TextAlign.right,
              style: typography.monoSmall.copyWith(color: palette.fg2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              line.content.isEmpty ? ' ' : line.content,
              style: typography.mono.copyWith(color: palette.fg0, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}
