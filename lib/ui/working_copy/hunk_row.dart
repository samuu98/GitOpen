import 'package:flutter/material.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/diff_horizontal_scroll.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class HunkRow extends StatelessWidget {
  const HunkRow({
    required this.hunk,
    required this.index,
    required this.staged,
    required this.isChecked,
    required this.onToggle,
    required this.selectedLines,
    required this.onToggleLine,
    required this.onAction,
    this.onStash,
    this.pending = false,
    this.selectable = true,
    super.key,
  });
  final DiffHunk hunk;
  final int index;

  /// Whether this hunk belongs to a staged row. Drives the inline action:
  /// staged → unstage the hunk; unstaged → discard it.
  final bool staged;
  final bool isChecked;
  final VoidCallback onToggle;
  final Set<int> selectedLines;
  final ValueChanged<int> onToggleLine;

  /// Inline per-hunk action: discard (unstaged) or unstage (staged).
  final VoidCallback? onAction;
  final VoidCallback? onStash;
  final bool pending;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return ColoredBox(
      color: palette.bg0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: selectable,
            selected: selectable ? isChecked : null,
            label:
                '${selectable ? (isChecked ? 'Selected ' : 'Unselected ') : ''}'
                'hunk ${index + 1}, ${hunk.header}',
            child: AppAnimatedRow(
              selected: isChecked,
              onTap: pending || !selectable ? null : onToggle,
              tooltip: selectable ? 'Select hunk ${index + 1}' : null,
              padding: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.only(
                  left: 32,
                  right: 8,
                  top: 3,
                  bottom: 3,
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 13,
                      child: selectable
                          ? Icon(
                              isChecked
                                  ? Icons.check_box
                                  : Icons.check_box_outline_blank,
                              size: 13,
                              color: palette.fg2,
                            )
                          : null,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        hunk.header,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.accentRemote,
                          fontSize: 11,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    if (selectable && !staged)
                      AppIconButton(
                        onPressed: pending ? null : onStash,
                        icon: Icons.inventory_outlined,
                        tooltip: 'Stash hunk ${index + 1}',
                        size: 24,
                        iconSize: 13,
                      ),
                    if (selectable)
                      AppIconButton(
                        icon: staged ? Icons.remove_circle_outline : Icons.undo,
                        tooltip: staged
                            ? 'Unstage hunk ${index + 1}'
                            : 'Discard hunk ${index + 1}',
                        onPressed: pending ? null : onAction,
                        danger: !staged,
                        size: 24,
                        iconSize: 13,
                      ),
                  ],
                ),
              ),
            ),
          ),
          DiffHorizontalScroll(
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (lineIndex, line) in hunk.lines.indexed)
                    _HunkLineRow(
                      line: line,
                      selectable:
                          selectable && line.kind != DiffLineKind.context,
                      isChecked: selectedLines.contains(lineIndex),
                      onToggle: pending ? null : () => onToggleLine(lineIndex),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HunkLineRow extends StatelessWidget {
  const _HunkLineRow({
    required this.line,
    required this.isChecked,
    required this.onToggle,
    required this.selectable,
  });
  final DiffLine line;
  final bool isChecked;
  final VoidCallback? onToggle;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final (prefix, bg) = switch (line.kind) {
      DiffLineKind.addition => (
        '+',
        palette.accentCurrent.withValues(alpha: 0.08),
      ),
      DiffLineKind.deletion => ('-', palette.accentErr.withValues(alpha: 0.10)),
      DiffLineKind.context => (' ', Colors.transparent),
    };
    final changeLabel = line.kind == DiffLineKind.addition
        ? 'addition'
        : 'deletion';
    return AppAnimatedRow(
      selected: selectable && isChecked,
      onTap: selectable ? onToggle : null,
      tooltip: selectable ? 'Select $changeLabel line' : null,
      padding: EdgeInsets.zero,
      child: Semantics(
        button: selectable,
        selected: selectable ? isChecked : null,
        label: switch (line.kind) {
          DiffLineKind.context => 'Context line ${line.content}',
          _ =>
            '${selectable ? (isChecked ? 'Selected ' : 'Unselected ') : ''}'
                '$changeLabel line ${line.content}',
        },
        child: Container(
          color: bg,
          padding: const EdgeInsets.only(
            left: 50,
            right: 12,
            top: 1,
            bottom: 1,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                child: selectable
                    ? Icon(
                        isChecked
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        size: 12,
                        color: palette.fg2,
                      )
                    : null,
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 12,
                child: Text(
                  prefix,
                  style: TextStyle(
                    color: palette.fg3,
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              Text(
                line.content,
                softWrap: false,
                style: TextStyle(
                  color: palette.fg1,
                  fontSize: 11,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
