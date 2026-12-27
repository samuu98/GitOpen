import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/code_lines.dart';
import 'package:gitopen/ui/file_history/file_history_providers.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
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
            final metrics = CodeMetrics.of(context);
            final scale = MediaQuery.textScalerOf(context);
            final longest = lines.fold<int>(
              0,
              (n, line) => math.max(n, line.content.length),
            );
            return LayoutBuilder(
              builder: (context, room) {
                final compact = room.maxWidth < scale.scale(600);
                final credit = scale.scale(compact ? 154 : 240);
                final height = metrics.rowHeight;
                return CodeScroll(
                  vertical: scroll,
                  width: credit + 24 + metrics.widthOf(longest),
                  slivers: [
                    SliverLayoutBuilder(
                      builder: (context, sliver) {
                        // Keep the credit until its text starts to clip.
                        final first = ((sliver.scrollOffset - 2) / height)
                            .ceil();
                        return SliverFixedExtentList.builder(
                          itemExtent: height,
                          itemCount: lines.length,
                          itemBuilder: (_, i) => _BlameRow(
                            line: lines[i],
                            credit: credit,
                            compact: compact,
                            show: i == first ||
                                i > first && lines[i - 1].sha != lines[i].sha,
                          ),
                        );
                      },
                    ),
                  ],
                );
              },
            );
          },
        );
  }
}

class _BlameRow extends StatelessWidget {
  const _BlameRow({
    required this.line,
    required this.credit,
    required this.compact,
    required this.show,
  });
  final BlameLine line;
  final double credit;
  final bool compact;
  final bool show;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Tooltip(
            message: '${line.sha.value}\n${line.authorName}',
            child: SizedBox(
              width: credit,
              child: Row(
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: show ? 4 : 0),
                    child: SizedBox(
                      width: 2,
                      height: double.infinity,
                      child: ColoredBox(color: palette.accentRemote),
                    ),
                  ),
                  if (show) ...[
                    const SizedBox(width: 8),
                    if (!compact) ...[
                      Text(
                        line.sha.short(),
                        style: typography.monoSmall.copyWith(
                          color: palette.accentRemote,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        line.authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: typography.caption.copyWith(color: palette.fg2),
                      ),
                    ),
                    Text(
                      versionDay(line.authorTime),
                      style: typography.caption.copyWith(color: palette.fg2),
                    ),
                  ],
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
              softWrap: false,
              style: typography.mono.copyWith(color: palette.fg0, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}
