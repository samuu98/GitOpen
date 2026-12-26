import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Two-pane horizontal split with a draggable vertical handle in between.
/// Right pane fills the leftover space; left pane is the resizable one.
///
/// - Drag the handle to resize, or move it with the arrows.
/// - Double-click resets the left pane to [defaultLeft].
/// - Left width is clamped to [minLeft] .. (parent width - [minRight]).
class HorizontalSplitter extends StatefulWidget {
  const HorizontalSplitter({
    required this.left,
    required this.right,
    super.key,
    this.defaultLeft = 380,
    this.minLeft = 380,
    this.minRight = 320,
    this.handleWidth = 5,
    this.initialLeft,
    this.onResized,
  });
  final Widget left;
  final Widget right;
  final double defaultLeft;
  final double minLeft;
  final double minRight;
  final double handleWidth;

  /// The width to start with, when it is not [defaultLeft]: one that
  /// [onResized] reported before.
  final double? initialLeft;
  final ValueChanged<double>? onResized;

  @override
  State<HorizontalSplitter> createState() => _HorizontalSplitterState();
}

class _HorizontalSplitterState extends State<HorizontalSplitter> {
  static const double _step = 24;

  late double _left = widget.initialLeft ?? widget.defaultLeft;
  bool _hover = false;
  bool _dragging = false;
  bool _focused = false;

  /// What the width available leaves to the left pane.
  double _maxLeft = double.infinity;

  double _inside(double left) => left.clamp(widget.minLeft, _maxLeft);

  void _to(double left) {
    setState(() => _left = _inside(left));
    widget.onResized?.call(_left);
  }

  void _by(double delta) => _to(_inside(_left) + delta);

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
        _by(_step);
      case LogicalKeyboardKey.arrowLeft:
        _by(-_step);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        _maxLeft = max(widget.minLeft, constraints.maxWidth - widget.minRight);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: _inside(_left), child: widget.left),
            Semantics(
              container: true,
              slider: true,
              label: 'Width of the left side',
              onIncrease: () => _by(_step),
              onDecrease: () => _by(-_step),
              child: Focus(
                onKeyEvent: _onKey,
                onFocusChange: (focused) => setState(() => _focused = focused),
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  onEnter: (_) => setState(() => _hover = true),
                  onExit: (_) => setState(() => _hover = false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (_) =>
                        setState(() => _dragging = true),
                    onHorizontalDragUpdate: (d) =>
                        setState(() => _left = _inside(_left + d.delta.dx)),
                    onHorizontalDragEnd: (_) {
                      setState(() => _dragging = false);
                      widget.onResized?.call(_left);
                    },
                    onDoubleTap: () => _to(widget.defaultLeft),
                    child: Container(
                      width: widget.handleWidth,
                      color: _focused
                          ? palette.interactionFocusRing
                          : _dragging
                          ? palette.accentCurrent
                          : (_hover ? palette.borderStrong : palette.border),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: widget.right),
          ],
        );
      },
    );
  }
}
