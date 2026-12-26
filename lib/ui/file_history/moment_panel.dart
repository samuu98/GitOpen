import 'package:flutter/material.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/file_history/line_transition.dart';
import 'package:gitopen/application/file_history/version_contents.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Who made the version under the cursor, when and why, and what can be done
/// with it.
class MomentPanel extends StatelessWidget {
  const MomentPanel({
    required this.versions,
    required this.index,
    required this.announced,
    required this.text,
    required this.before,
    required this.comparing,
    required this.onCompare,
    required this.onBringBack,
    required this.cannotBringBack,
    this.note,
    super.key,
  });
  final List<FileVersion> versions;
  final int index;

  /// The version a screen reader is told: the one the cursor stopped on.
  final int announced;

  /// The texts of this version and of the one before, when they are texts and
  /// are read.
  final VersionText? text;
  final VersionText? before;
  final bool comparing;
  final VoidCallback? onCompare;
  final VoidCallback? onBringBack;
  final String? cannotBringBack;

  /// Why this version is on show for the commit that was asked for.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final version = versions[index];
    final quiet = typography.body.copyWith(color: palette.fg2);
    return SingleChildScrollView(
      padding: spacing.panel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            liveRegion: true,
            label: [
              describeVersion(versions, announced),
              if (announced == index) ?note,
            ].join('. '),
            child: ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Tooltip(
                    message: version.summary,
                    child: Text(
                      version.summary,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: typography.title.copyWith(color: palette.fg0),
                    ),
                  ),
                  SizedBox(height: spacing.md),
                  Row(
                    children: [
                      AuthorAvatar(
                        name: version.authorName,
                        email: version.authorEmail,
                        size: 22,
                      ),
                      SizedBox(width: spacing.sm),
                      Expanded(
                        child: Text(
                          version.authorName,
                          overflow: TextOverflow.ellipsis,
                          style: quiet,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: spacing.sm),
                  Text(
                    '${versionDay(version.when)}, '
                    'version ${index + 1} of ${versions.length}',
                    style: quiet,
                  ),
                  if (note case final note?) ...[
                    SizedBox(height: spacing.sm),
                    Text(
                      note,
                      style: typography.body.copyWith(color: palette.fg0),
                    ),
                  ],
                ],
              ),
            ),
          ),
          SizedBox(height: spacing.lg),
          _PanelButton('Bring this version back', onTap: onBringBack),
          if (cannotBringBack case final why?) ...[
            SizedBox(height: spacing.xxs),
            Text(why, style: typography.meta.copyWith(color: palette.fg2)),
          ],
          SizedBox(height: spacing.sm),
          _PanelButton(
            comparing ? 'Back to the code' : 'Compare with now',
            onTap: onCompare,
          ),
          SizedBox(height: spacing.lg),
          // Not on the way: they compare two texts.
          for (final fact in announced == index ? _facts() : const <String>[])
            Padding(
              padding: EdgeInsets.only(bottom: spacing.xs),
              child: Text(fact, style: quiet),
            ),
        ],
      ),
    );
  }

  List<String> _facts() {
    final version = versions[index];
    final text = this.text;
    final before = this.before;
    String lines(int count) => count == 1 ? '1 line' : '$count lines';
    var arrived = 0;
    var left = 0;
    if (text != null && before != null) {
      final stayed = matchLines(
        before.lines,
        text.lines,
      ).where((line) => line >= 0).length;
      arrived = text.lines.length - stayed;
      left = before.lines.length - stayed;
    }
    return [
      if (index == 0) 'The first version of the file.',
      if (version.previousPath case final from?) 'Renamed from $from.',
      if (index > 0 &&
          version.change == FileChangeKind.added &&
          versions[index - 1].blob == null)
        'Added again after it was deleted.',
      if (arrived > 0 || left > 0)
        [
          if (arrived > 0) '${lines(arrived)} added',
          if (left > 0) '${lines(left)} removed',
        ].join(', '),
      if (index > 0 && version.blob != null)
        if (version.blob == versions[index - 1].blob) ...[
          if (version.kind != versions[index - 1].kind)
            version.kind == FileVersionKind.executable
                ? 'Same content, now executable.'
                : 'Same content, no longer executable.'
          else if (version.previousPath != null)
            'Same content.',
        ] else if (text != null && before != null && arrived + left == 0)
          text.ending != before.ending
              ? 'Only the line endings changed.'
              : 'Only the newline at the end changed.',
      if (text != null && !text.closed) 'No newline at the end of the file.',
    ];
  }
}

/// A button as wide as the panel, with its label in the middle.
class _PanelButton extends StatelessWidget {
  const _PanelButton(this.label, {required this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppInteractiveSurface(
      onTap: onTap,
      semanticLabel: label,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      baseColor: palette.bg3,
      hoverColor: palette.bg4,
      foregroundColor: palette.fg0,
      child: (context, visual) => Text(
        label,
        textAlign: TextAlign.center,
        style: AppTypography.of(
          context,
        ).body.copyWith(color: visual.foreground),
      ),
    );
  }
}
