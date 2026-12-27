import 'package:flutter/material.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/sheet_place.dart';
import 'package:intl/intl.dart';

String countLines(int count) => '$count ${count == 1 ? 'line' : 'lines'}';

/// The letter of a change, in its colour.
class ChangeLetter extends StatelessWidget {
  const ChangeLetter({required this.state, super.key});
  final WorkingFileState state;

  static String nameOf(WorkingFileState state) => switch (state) {
    WorkingFileState.added || WorkingFileState.untracked => 'new',
    WorkingFileState.modified || WorkingFileState.unmodified => 'modified',
    WorkingFileState.deleted => 'deleted',
    WorkingFileState.renamed => 'renamed',
    WorkingFileState.conflicted => 'in conflict',
    WorkingFileState.ignored => 'ignored',
  };

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final (letter, color) = switch (state) {
      WorkingFileState.added ||
      WorkingFileState.untracked => ('A', palette.onAdded),
      WorkingFileState.deleted => ('D', palette.accentErr),
      WorkingFileState.renamed => ('R', palette.accentCurrent),
      WorkingFileState.conflicted => ('U', palette.accentErr),
      WorkingFileState.ignored => ('I', palette.fg2),
      _ => ('M', palette.accentCurrent),
    };
    return Text(
      letter,
      style: AppTypography.of(context).bodyStrong.copyWith(color: color),
    );
  }
}

/// The surface of a row of the sheet that is taken with a click.
class _Row extends StatefulWidget {
  const _Row({
    required this.label,
    required this.taken,
    required this.current,
    required this.onTap,
    required this.onMenu,
    required this.builder,
    required this.height,
  });
  final String label;
  final bool? taken;
  final bool current;
  final double height;
  final VoidCallback onTap;
  final GestureTapDownCallback onMenu;
  final Widget Function(BuildContext context, {required bool active}) builder;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final outlined = _hover || widget.current;
    return Semantics(
      container: true,
      button: true,
      selected: widget.taken ?? false,
      label: widget.label,
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: widget.onTap,
          onSecondaryTapDown: widget.onMenu,
          child: SizedBox(
            height: widget.height,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: outlined
                    ? Border.all(
                        color: widget.current
                            ? palette.interactionFocusRing
                            : palette.borderStrong,
                        width: 1.5,
                      )
                    : null,
              ),
              child: widget.builder(context, active: outlined),
            ),
          ),
        ),
      ),
    );
  }
}

/// The name of a file over its lines. A click takes the file.
class SheetFileHeader extends StatelessWidget {
  const SheetFileHeader({
    required this.file,
    required this.name,
    required this.indent,
    required this.height,
    required this.closed,
    required this.current,
    required this.takes,
    required this.takenLines,
    required this.onToggleOpen,
    required this.onTake,
    required this.onMenu,
    this.onStash,
    this.onDiscard,
    super.key,
  });
  final SheetFile file;
  final String name;
  final double indent;
  final double height;
  final bool closed;
  final bool current;

  /// All, some or nothing of it.
  final bool? takes;
  final int takenLines;
  final VoidCallback onToggleOpen;
  final VoidCallback onTake;
  final GestureTapDownCallback onMenu;
  final VoidCallback? onStash;
  final VoidCallback? onDiscard;

  static final _count = NumberFormat.decimalPattern('en');

  String get _summary {
    final all = file.lineCount;
    if (file.isConflicted) return 'in conflict';
    if (all == 0) return takes ?? false ? 'taken' : '';
    if (takes ?? false) return '${countLines(all)} changed, all taken';
    if (takenLines == 0) return '${countLines(all)} changed';
    return '$takenLines of ${countLines(all)} taken';
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final old = file.oldPath;
    final path = old == null || old == file.path ? name : '$old → $name';
    final show = closed && file.startsFolded
        ? 'Show ${_count.format(file.changedLines)} lines'
        : null;
    return SelectionContainer.disabled(
      child: _Row(
        label:
            '${file.path}, ${ChangeLetter.nameOf(file.state)}, '
            '${_summary.isEmpty ? file.note ?? '' : _summary}',
        taken: takes,
        current: current,
        onTap: onTake,
        onMenu: onMenu,
        height: height,
        builder: (context, {required active}) => Padding(
          padding: EdgeInsets.only(left: 2 + indent, right: 10),
          child: Row(
            children: [
              _Chevron(
                closed: closed,
                tooltip: '${closed ? 'Open' : 'Close'} ${file.path}',
                onTap: onToggleOpen,
              ),
              ExcludeSemantics(child: ChangeLetter(state: file.state)),
              const SizedBox(width: 10),
              Flexible(
                child: Tooltip(
                  message: file.path,
                  waitDuration: const Duration(milliseconds: 500),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: path,
                          style: typography.bodyStrong.copyWith(
                            color: palette.fg0,
                          ),
                        ),
                        if (show == null) TextSpan(text: '    $_summary'),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typography.body.copyWith(color: palette.fg2),
                  ),
                ),
              ),
              if (show != null)
                AppInteractiveSurface(
                  onTap: onToggleOpen,
                  semanticLabel: show,
                  alignment: null,
                  padding: const EdgeInsets.all(6),
                  child: (context, visual) => Text(
                    show,
                    style: typography.meta.copyWith(color: palette.fg0),
                  ),
                ),
              const SizedBox(width: 6),
              Text(
                takes ?? false ? 'Bring back' : 'Take file',
                style: typography.meta.copyWith(color: palette.fg2),
              ),
              if (active) ...[
                const SizedBox(width: 6),
                if (onStash != null)
                  AppIconButton(
                    icon: Icons.inventory_outlined,
                    tooltip: 'Stash file',
                    onPressed: onStash,
                    size: 24,
                    iconSize: 14,
                  ),
                if (onDiscard != null)
                  AppIconButton(
                    icon: file.isUntracked ? Icons.delete_outline : Icons.undo,
                    tooltip: file.isUntracked
                        ? 'Delete file'
                        : 'Discard changes',
                    onPressed: onDiscard,
                    danger: true,
                    size: 24,
                    iconSize: 14,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens or closes a file. The keys have the arrows for it, so this takes no
/// focus, and costs a file that scrolls into sight much less than a button.
class _Chevron extends StatefulWidget {
  const _Chevron({
    required this.closed,
    required this.tooltip,
    required this.onTap,
  });
  final bool closed;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_Chevron> createState() => _ChevronState();
}

class _ChevronState extends State<_Chevron> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: Semantics(
        button: true,
        onTap: widget.onTap,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: widget.onTap,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _hover ? palette.interactionHover : null,
                borderRadius: AppRadii.of(context).controlRadius,
              ),
              child: SizedBox(
                width: 32,
                height: double.infinity,
                child: Icon(
                  widget.closed ? Icons.chevron_right : Icons.expand_more,
                  size: 16,
                  color: _hover ? palette.fg0 : palette.fg2,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Where a block stands in the file. A click takes the block.
class SheetBlockHeader extends StatelessWidget {
  const SheetBlockHeader({
    required this.block,
    required this.current,
    required this.height,
    required this.taken,
    required this.onTake,
    required this.onMenu,
    this.onStash,
    this.onDiscard,
    super.key,
  });
  final SheetBlock block;
  final bool current;
  final double height;
  final bool taken;
  final VoidCallback onTake;
  final GestureTapDownCallback onMenu;
  final VoidCallback? onStash;
  final VoidCallback? onDiscard;

  String get _where {
    final now = block.lines.map((l) => l.line.newLine).nonNulls;
    final numbers = now.isEmpty
        ? block.lines.map((l) => l.line.oldLine).nonNulls
        : now;
    if (numbers.isEmpty) return 'Lines';
    return numbers.length == 1
        ? 'Line ${numbers.first}'
        : 'Lines ${numbers.first} to ${numbers.last}';
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).meta.copyWith(color: palette.fg2);
    return SelectionContainer.disabled(
      child: _Row(
        label: '$_where, block',
        taken: taken,
        current: current,
        onTap: onTake,
        onMenu: onMenu,
        height: height,
        builder: (context, {required active}) => Padding(
          padding: const EdgeInsets.only(left: 40, right: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _where,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
              if (active) ...[
                if (onStash != null)
                  AppIconButton(
                    icon: Icons.inventory_outlined,
                    tooltip: 'Stash block',
                    onPressed: onStash,
                    size: 20,
                    iconSize: 13,
                  ),
                if (onDiscard != null)
                  AppIconButton(
                    icon: Icons.undo,
                    tooltip: 'Discard block',
                    onPressed: onDiscard,
                    danger: true,
                    size: 20,
                    iconSize: 13,
                  ),
                const SizedBox(width: 6),
                Text(taken ? 'Bring back' : 'Take block', style: style),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A folder in the tree of changed files.
class SheetFolder extends StatelessWidget {
  const SheetFolder({
    required this.name,
    required this.indent,
    required this.height,
    required this.closed,
    required this.current,
    required this.onToggleOpen,
    required this.onMenu,
    super.key,
  });
  final String name;
  final double indent;
  final double height;
  final bool closed;
  final bool current;
  final VoidCallback onToggleOpen;
  final GestureTapDownCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SelectionContainer.disabled(
      child: _Row(
        label: '${closed ? 'Open' : 'Close'} folder $name',
        taken: false,
        current: current,
        onTap: onToggleOpen,
        onMenu: onMenu,
        height: height,
        builder: (context, {required active}) => Padding(
          padding: EdgeInsets.only(left: 10 + indent, right: 10),
          child: Row(
            children: [
              Icon(
                closed ? Icons.chevron_right : Icons.expand_more,
                size: 16,
                color: palette.fg2,
              ),
              const SizedBox(width: 6),
              Icon(Icons.folder_outlined, size: 14, color: palette.fg2),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: palette.fg2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
