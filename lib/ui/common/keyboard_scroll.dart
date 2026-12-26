import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Lets the keys scroll the vertical view of [controller] while [builder]'s
/// focus node, or something under it, has the focus. The focus shows when it
/// came from the keyboard; a view with nothing to scroll does not take it.
class KeyboardScroll extends StatefulWidget {
  const KeyboardScroll({
    required this.controller,
    required this.builder,
    super.key,
  });

  final ScrollController controller;
  final Widget Function(BuildContext context, FocusNode focusNode) builder;

  @override
  State<KeyboardScroll> createState() => _KeyboardScrollState();
}

class _KeyboardScrollState extends State<KeyboardScroll> {
  static const _line = 40.0;

  final FocusNode _focus = FocusNode(debugLabel: 'scroll');
  bool _pointer = false;
  bool _ring = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _onFocus() {
    final ring = _focus.hasPrimaryFocus && !_pointer;
    if (ring != _ring && mounted) setState(() => _ring = ring);
  }

  void _by(double Function(ScrollPosition position) distance) {
    final position = widget.controller.position;
    widget.controller.jumpTo(
      (position.pixels + distance(position)).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _by((_) => _line),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _by((_) => -_line),
        const SingleActivator(LogicalKeyboardKey.pageDown): () =>
            _by((p) => p.viewportDimension - _line),
        const SingleActivator(LogicalKeyboardKey.pageUp): () =>
            _by((p) => _line - p.viewportDimension),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            _by((p) => -p.pixels),
        const SingleActivator(LogicalKeyboardKey.end): () =>
            _by((p) => p.maxScrollExtent - p.pixels),
      },
      child: Listener(
        onPointerDown: (_) => _pointer = true,
        onPointerUp: (_) => WidgetsBinding.instance.addPostFrameCallback((_) {
          _pointer = false;
        }),
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            if (notification.metrics.axis == Axis.vertical) {
              _focus.skipTraversal = notification.metrics.maxScrollExtent <= 0;
            }
            return false;
          },
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: AppRadii.of(context).signRadius,
              border: Border.all(
                color: _ring
                    ? AppPalette.of(context).interactionFocusRing
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: widget.builder(context, _focus),
          ),
        ),
      ),
    );
  }
}
