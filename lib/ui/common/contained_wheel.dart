import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Keeps the wheel to the scroll view it started on. A scroll that reaches the
/// end of a list inside [child] stops there; what is around moves only with a
/// new scroll.
class ContainedWheel extends StatefulWidget {
  const ContainedWheel({required this.child, super.key});

  final Widget child;

  @override
  State<ContainedWheel> createState() => _ContainedWheelState();
}

class _ContainedWheelState extends State<ContainedWheel> {
  /// Longer than this without the wheel, and the next notch is a new scroll.
  static const _pause = Duration(milliseconds: 250);

  Duration? _last;

  /// The current scroll moved something in here.
  bool _inside = false;

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final last = _last;
    if (last == null || event.timeStamp - last > _pause) _inside = false;
    _last = event.timeStamp;
    // Whoever is deeper has registered already, and the first one wins.
    if (_inside) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {});
    }
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical) _inside = true;
          return false;
        },
        child: Listener(onPointerSignal: _onSignal, child: widget.child),
      );
}
