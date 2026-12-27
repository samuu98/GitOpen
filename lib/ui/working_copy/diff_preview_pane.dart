import 'package:flutter/material.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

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
            roomUnder: HunkLines.scrollbarRoom,
            gutterWidth: 34,
            prefixWidth: 12,
          ),
        ],
      ),
    );
  }
}
