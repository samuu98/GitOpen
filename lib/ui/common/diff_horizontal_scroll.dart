import 'package:flutter/material.dart';

/// Wraps a vertical stack of diff rows so long lines become reachable by
/// horizontal scrolling instead of being clipped.
///
/// The content is allowed to take its natural width; the [LayoutBuilder]
/// captures the viewport width and applies it as a `minWidth`, so the content
/// still fills the pane (and row backgrounds reach the right edge) when it is
/// narrower than the viewport.
class DiffHorizontalScroll extends StatefulWidget {
  const DiffHorizontalScroll({required this.child, super.key});

  final Widget child;

  @override
  State<DiffHorizontalScroll> createState() => _DiffHorizontalScrollState();
}

class _DiffHorizontalScrollState extends State<DiffHorizontalScroll> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Scrollbar(
          controller: _controller,
          thumbVisibility: true,
          thickness: 8,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(
              scrollbars: false,
            ),
            child: SingleChildScrollView(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: _View(
                  controller: _controller,
                  width: constraints.maxWidth,
                  child: widget.child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The part of a [DiffHorizontalScroll] in sight.
class _View extends InheritedWidget {
  const _View({
    required this.controller,
    required this.width,
    required super.child,
  });
  final ScrollController controller;
  final double width;

  @override
  bool updateShouldNotify(_View oldWidget) =>
      width != oldWidget.width || controller != oldWidget.controller;
}

/// Inside a [DiffHorizontalScroll], as wide as what is in sight and still
/// while the lines around it scroll sideways.
class PinnedToView extends StatelessWidget {
  const PinnedToView({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final view = context.dependOnInheritedWidgetOfExactType<_View>()!;
    return Align(
      alignment: Alignment.topLeft,
      heightFactor: 1,
      child: AnimatedBuilder(
        animation: view.controller,
        builder: (context, child) => Transform.translate(
          offset: Offset(
            view.controller.hasClients ? view.controller.offset : 0,
            0,
          ),
          child: child,
        ),
        child: SizedBox(width: view.width, child: child),
      ),
    );
  }
}
