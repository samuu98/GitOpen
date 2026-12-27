import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Lets [lines] be selected in [child], where each stands in a
/// [SelectableLine]. A copy has every line on its own, in full, and also those
/// that are not built.
class SelectableLines extends StatefulWidget {
  const SelectableLines({required this.lines, required this.child, super.key});

  final List<String> lines;
  final Widget child;

  @override
  State<SelectableLines> createState() => _SelectableLinesState();
}

class _SelectableLinesState extends State<SelectableLines> {
  late final _selection = _LinesSelection(() => widget.lines);

  @override
  void didUpdateWidget(SelectableLines oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lines, widget.lines)) _selection.left.clear();
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionArea(
    child: SelectionContainer(delegate: _selection, child: widget.child),
  );
}

/// The line at [index] of the [SelectableLines] around it.
class SelectableLine extends StatefulWidget {
  const SelectableLine({required this.index, required this.child, super.key});

  final int index;
  final Widget child;

  @override
  State<SelectableLine> createState() => _SelectableLineState();
}

class _SelectableLineState extends State<SelectableLine> {
  final _own = StaticSelectionContainerDelegate();
  _LinesSelection? _all;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _all ??=
        context.findAncestorStateOfType<_SelectableLinesState>()?._selection
          ?..enter(widget.index, _own);
  }

  @override
  void didUpdateWidget(SelectableLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    _all
      ?..leave(oldWidget.index, _own)
      ..enter(widget.index, _own);
  }

  @override
  void dispose() {
    _all?.leave(widget.index, _own);
    _own.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SelectionContainer(delegate: _own, child: widget.child);
}

/// Select all fails in Flutter when an end of the selection is out of view.
base mixin SelectionEndsOutOfView on MultiSelectableSelectionContainerDelegate {
  static const _outOfView = SelectionPoint(
    localPosition: Offset.zero,
    lineHeight: 0,
    handleType: TextSelectionHandleType.collapsed,
  );

  @override
  SelectionGeometry getSelectionGeometry() {
    final geometry = super.getSelectionGeometry();
    if (!geometry.hasSelection) return geometry;
    return geometry.copyWith(
      startSelectionPoint: geometry.startSelectionPoint ?? _outOfView,
      endSelectionPoint: geometry.endSelectionPoint ?? _outOfView,
    );
  }
}

final class _LinesSelection extends MultiSelectableSelectionContainerDelegate
    with SelectionEndsOutOfView {
  _LinesSelection(this.lines);

  final List<String> Function() lines;
  final _built = <int, StaticSelectionContainerDelegate>{};

  /// What was selected of the lines that are out of view now.
  final left = <int, String>{};
  bool _all = false;

  void enter(int index, StaticSelectionContainerDelegate line) {
    _built[index] = line;
    left.remove(index);
  }

  void leave(int index, StaticSelectionContainerDelegate line) {
    if (_built[index] != line) return;
    _built.remove(index);
    if (_textOf(line) case final text?) left[index] = text;
  }

  /// The scroll view is the only child, and brings its own up to date.
  @override
  void ensureChildUpdated(Selectable selectable) {}

  /// Null when only an end of the selection touches [line].
  static String? _textOf(StaticSelectionContainerDelegate line) {
    final text = line.getSelectedContent()?.plainText;
    return text == null || text.isEmpty ? null : text;
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    _all = event is SelectAllSelectionEvent;
    // A new selection, and not the other end of this one.
    if (event.type != SelectionEventType.endEdgeUpdate) left.clear();
    return super.dispatchSelectionEvent(event);
  }

  @override
  SelectedContent? getSelectedContent() {
    final lines = this.lines();
    if (_all) return SelectedContent(plainText: lines.join('\n'));
    final chosen = {
      ...left,
      for (final MapEntry(:key, :value) in _built.entries) key: ?_textOf(value),
    };
    if (chosen.isEmpty) return super.getSelectedContent();
    final first = chosen.keys.reduce(math.min);
    final last = chosen.keys.reduce(math.max);
    return SelectedContent(
      plainText: [
        for (var i = first; i <= last; i++)
          i == first || i == last ? chosen[i]! : lines[i],
      ].join('\n'),
    );
  }
}
