import 'package:flutter/material.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Small colored badge for a file's [FileChangeKind].
///
/// [compact] shows a single letter (M/A/D/R/C/T/U) for dense lists such as the
/// commit's changed-files overview; otherwise the full word (modified…).
class FileKindBadge extends StatelessWidget {
  const FileKindBadge({required this.kind, this.compact = false, super.key});
  final FileChangeKind kind;
  final bool compact;

  /// Height of any badge at the current text scale.
  static double heightOf(BuildContext context) =>
      2 +
      DiffMetrics.heightOf(context, AppTypography.of(context).captionStrong);

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final (bg, fg) = _colors(p);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.of(context).xs,
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppRadii.of(context).signRadius,
      ),
      child: Text(
        compact ? _letter : kind.name,
        style: AppTypography.of(context).captionStrong.copyWith(color: fg),
      ),
    );
  }

  String get _letter => switch (kind) {
    FileChangeKind.added => 'A',
    FileChangeKind.deleted => 'D',
    FileChangeKind.modified => 'M',
    FileChangeKind.renamed => 'R',
    FileChangeKind.copied => 'C',
    FileChangeKind.typeChanged => 'T',
    FileChangeKind.unmerged => 'U',
  };

  (Color, Color) _colors(AppPalette p) => switch (kind) {
    FileChangeKind.added => (p.addedBg, p.onAdded),
    FileChangeKind.deleted ||
    FileChangeKind.unmerged => (p.removedBg, p.accentErr),
    FileChangeKind.modified => (p.warnBg, p.accentWarn),
    FileChangeKind.renamed ||
    FileChangeKind.copied => (p.bgAccent, p.accentRemote),
    FileChangeKind.typeChanged => (p.bg4, p.fg2),
  };
}
