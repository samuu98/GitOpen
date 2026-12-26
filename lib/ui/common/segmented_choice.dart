import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/gliding_marker.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// One choice among a few, all in sight: parts of the same width in a track,
/// or tabs with a line under the current one. It is one stop of the Tab key,
/// and the arrows choose.
class SegmentedChoice<T extends Object> extends StatefulWidget {
  const SegmentedChoice({
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    super.key,
    this.icons,
  }) : tabs = false;

  const SegmentedChoice.tabs({
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    super.key,
  }) : tabs = true,
       icons = null;

  /// What is chosen here, for screen readers.
  final String label;

  /// What can be chosen, each with its name.
  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  /// Shown instead of the names, which become tooltips.
  final Map<T, IconData>? icons;
  final bool tabs;

  @override
  State<SegmentedChoice<T>> createState() => _SegmentedChoiceState<T>();
}

class _SegmentedChoiceState<T extends Object>
    extends State<SegmentedChoice<T>> {
  final Map<T, FocusNode> _nodes = {};

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final values = widget.options.keys.toList();
    final at = values.indexOf(widget.value);
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowDown => at + 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowUp => at - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => values.length - 1,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    final value = values[to % values.length];
    _nodes[value]!.requestFocus();
    if (value != widget.value) widget.onChanged(value);
    return KeyEventResult.handled;
  }

  Map<Object, Rect> _places(Size size) {
    final width = size.width / widget.options.length;
    const line = 2.0;
    return {
      for (final (i, value) in widget.options.keys.indexed)
        value: widget.tabs
            ? Rect.fromLTWH(i * width, size.height - line, width, line)
            : Rect.fromLTWH(i * width, 0, width, size.height),
    };
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final radii = AppRadii.of(context);
    final marker = Positioned.fill(
      child: IgnorePointer(
        child: GlidingMarker(
          selected: widget.value,
          places: _places,
          color: widget.tabs ? palette.accentCurrent : palette.bg1,
          radius: widget.tabs ? BorderRadius.zero : radii.signRadius,
        ),
      ),
    );
    final group = IntrinsicWidth(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (!widget.tabs) marker,
          Row(
            children: [
              for (final MapEntry(key: value, value: name)
                  in widget.options.entries)
                Expanded(child: _part(context, value, name)),
            ],
          ),
          if (widget.tabs) marker,
        ],
      ),
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: widget.label,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: widget.tabs
            ? group
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.bg3,
                  borderRadius: radii.controlRadius,
                ),
                child: Padding(padding: const EdgeInsets.all(2), child: group),
              ),
      ),
    );
  }

  Widget _part(BuildContext context, T value, String name) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final selected = value == widget.value;
    final icon = widget.icons?[value];
    final node = _nodes[value] ??= FocusNode(debugLabel: name);
    return AppInteractiveSurface(
      onTap: () {
        if (!selected) widget.onChanged(value);
      },
      selected: selected,
      marked: true,
      semanticLabel: name,
      tooltip: icon == null ? null : name,
      focusNode: node..skipTraversal = !selected,
      height: widget.tabs
          ? spacing.regularControlHeight
          : spacing.compactControlHeight - 4,
      padding: EdgeInsets.symmetric(
        horizontal: widget.tabs
            ? spacing.lg
            : icon == null
            ? spacing.md
            : spacing.xs,
      ),
      borderRadius: widget.tabs ? null : AppRadii.of(context).signRadius,
      hoverColor: widget.tabs ? null : palette.bg4,
      foregroundColor: selected ? palette.fg0 : palette.fg2,
      child: (context, visual) => icon == null
          ? ExcludeSemantics(
              child: Text(
                name,
                maxLines: 1,
                style: typography.body.copyWith(color: visual.foreground),
              ),
            )
          : Icon(
              icon,
              size: spacing.regularIconSize,
              color: visual.foreground,
            ),
    );
  }
}
