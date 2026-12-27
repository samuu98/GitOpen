import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gitopen/application/file_history/line_transition.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/ui/common/code_lines.dart';
import 'package:gitopen/ui/common/selectable_lines.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/result_editor.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The conflict of [draft] on screen: what each side has, and the file as it
/// will be.
class TextConflictView extends StatefulWidget {
  const TextConflictView({
    required this.draft,
    required this.ours,
    required this.theirs,
    required this.height,
    required this.stacked,
    required this.onToggle,
    required this.onNeither,
    required this.onEdited,
    required this.onLongLine,
    super.key,
  });

  final ConflictDraft draft;
  final SideLook ours;
  final SideLook theirs;

  /// Room for the cards and the result.
  final double height;

  /// One thing under the other, each with a height of its own.
  final bool stacked;

  /// Null while the file is being saved.
  final ValueChanged<Choice>? onToggle;
  final VoidCallback? onNeither;
  final VoidCallback onEdited;
  final VoidCallback onLongLine;

  @override
  State<TextConflictView> createState() => _TextConflictViewState();
}

class _TextConflictViewState extends State<TextConflictView> {
  final _editor = GlobalKey<ResultEditorState>();

  ConflictDraft get _draft => widget.draft;
  int get _segment => _draft.conflicts[_draft.current];

  /// The line before the conflict, as both sides have it.
  String? get _before => _segment == 0
      ? null
      : switch (_draft.segments[_segment - 1]) {
          PlainSegment(:final text) when text.isNotEmpty => text.substring(
            text.length < 2 ? 0 : text.lastIndexOf('\n', text.length - 2) + 1,
          ),
          _ => null,
        };

  Widget _code(
    CodeMetrics metrics,
    Choice? side,
    int rows,
    bool Function(int index) changed,
  ) {
    final (:block, :number) = _draft.sideOf(_segment, side);
    final before = _before;
    final lines = [
      for (final line in [?before, ...block.lines]) withoutEnding(line),
    ];
    final offset = before == null ? 0 : 1;
    return SizedBox(
      height: rows * metrics.rowHeight,
      child: SelectableLines(
        key: ValueKey((_segment, side)),
        lines: lines,
        child: CodeScroll(
          width: metrics.widthOf(
            math.max(block.cells, before == null ? 0 : cellsOf(before)),
          ),
          slivers: [
            SliverFixedExtentList.builder(
              itemExtent: metrics.rowHeight,
              itemCount: math.max(lines.length, offset + 1),
              itemBuilder: (context, i) => i >= lines.length
                  ? _nothing(metrics, side)
                  : SelectableLine(
                      index: i,
                      child: CodeRow(
                        metrics: metrics,
                        number: number == null ? null : number + i - offset,
                        text: lines[i],
                        added:
                            side != null && i >= offset && changed(i - offset),
                        removed:
                            side == null && i >= offset && changed(i - offset),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _nothing(CodeMetrics metrics, Choice? side) => Padding(
    padding: EdgeInsets.only(left: metrics.indent),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        side == null ? 'There was nothing here' : 'No lines here on this side',
        maxLines: 1,
        softWrap: false,
        style: AppTypography.of(
          context,
        ).meta.copyWith(color: AppPalette.of(context).fg2),
      ),
    ),
  );

  Widget _cards(CodeMetrics metrics) {
    final conflict = _draft.segments[_segment] as ConflictSegment;
    final choice = _draft.isTyped(_segment) ? null : _draft.choices[_segment];
    final hasBase = conflict.base != null;
    final base = _draft.sideOf(_segment, null).block.lines;
    final matches = {
      if (hasBase)
        for (final side in [Choice.ours, Choice.theirs])
          side: matchLines(base, _draft.sideOf(_segment, side).block.lines),
    };
    final unchanged = hasBase
        ? matches[Choice.ours]!.toSet().intersection(
            matches[Choice.theirs]!.toSet(),
          )
        : const <int>{};
    final longest =
        [
              Choice.ours,
              Choice.theirs,
              if (hasBase) null,
            ]
            .map((s) => _draft.sideOf(_segment, s).block.lines.length)
            .reduce(math.max);
    final most = (widget.height * 0.35 / metrics.rowHeight).floor();
    final rows = math.min(
      math.max(1, longest) + (_before == null ? 0 : 1),
      most.clamp(3, 14),
    );
    Widget card(SideLook look, Choice side, String key) => ConflictSideCard(
      look: look,
      kept: switch (choice) {
        null => false,
        Choice.both || Choice.bothReversed => true,
        _ => choice == side,
      },
      tooltip: 'Keep ${look.side.phrase} (Alt+$key)',
      onKeep: switch (widget.onToggle) {
        null => null,
        final toggle => () => toggle(side),
      },
      child: _code(
        metrics,
        side,
        rows,
        (i) => !hasBase || matches[side]![i] < 0,
      ),
    );
    return ConflictCards(
      stacked: widget.stacked,
      cards: [
        card(widget.ours, Choice.ours, '1'),
        if (hasBase)
          _base(_code(metrics, null, rows, (i) => !unchanged.contains(i))),
        card(widget.theirs, Choice.theirs, '2'),
      ],
    );
  }

  /// What both sides changed, which git writes with `merge.conflictStyle`.
  Widget _base(Widget code) {
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: spacing.compactControlHeight,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: spacing.md),
                child: Text(
                  'Before both',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).bodyStrong.copyWith(color: AppPalette.of(context).fg2),
                ),
              ),
            ),
          ),
          SizedBox(height: spacing.sm),
          code,
        ],
      ),
    );
  }

  String get _words {
    if (_draft.isTyped(_segment)) {
      return _draft.block(_segment).lines.isEmpty
          ? 'No lines kept'
          : 'Written by you';
    }
    final (ours, theirs) = (
      shortSideName(widget.ours.side.title),
      shortSideName(widget.theirs.side.title),
    );
    return switch (_draft.choices[_segment]) {
      null => 'Choose what to keep.',
      Choice.ours => '$ours kept',
      Choice.theirs => '$theirs kept',
      Choice.both || Choice.bothReversed => 'Both sides kept',
    };
  }

  Widget _result() {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Container(
      padding: EdgeInsets.symmetric(vertical: spacing.sm),
      foregroundDecoration: BoxDecoration(
        borderRadius: AppRadii.of(context).panelRadius,
        border: Border.all(color: palette.borderStrong, width: 1.5),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              spacing.md,
              0,
              spacing.sm,
              spacing.xxs,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: 'Result',
                      style: typography.bodyStrong.copyWith(color: palette.fg0),
                      children: [
                        TextSpan(
                          text: '   $_words',
                          style: typography.body.copyWith(
                            color: palette.fg2,
                            fontWeight: FontWeight.w400,
                            fontVariations: const [FontVariation('wght', 400)],
                          ),
                        ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                QuietButton(
                  label: 'Edit',
                  tooltip: 'Write this conflict yourself',
                  onPressed: () => _editor.currentState?.edit(),
                ),
                if (!_draft.isSolved(_segment))
                  QuietButton(
                    label: 'Keep neither',
                    onPressed: widget.onNeither,
                  ),
              ],
            ),
          ),
          Flexible(
            child: AbsorbPointer(
              absorbing: widget.onToggle == null,
              child: ResultEditor(
                key: _editor,
                draft: _draft,
                onChanged: widget.onEdited,
                onLongLine: widget.onLongLine,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final metrics = CodeMetrics.of(context);
    final result = _result();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.of(context).md,
      children: [
        _cards(metrics),
        if (widget.stacked)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: 14 * metrics.rowHeight),
            child: result,
          )
        else
          Flexible(child: result),
      ],
    );
  }
}
