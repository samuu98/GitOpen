import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// The mark of the current item of a group, laid behind or over its items: one
/// shape that moves from the old item to the new one, leading edge first and
/// tail after. A new choice on the way starts from where the mark is.
class GlidingMarker extends StatefulWidget {
  const GlidingMarker({
    required this.selected,
    required this.places,
    required this.color,
    super.key,
    this.radius = BorderRadius.zero,
    this.axis = Axis.horizontal,
  });

  /// The current item, a key of [places]. Null, or a missing key, no mark.
  final Object? selected;

  /// Where the mark of each item lies in a group of the given size.
  final Map<Object, Rect> Function(Size size) places;
  final Color color;
  final BorderRadius radius;

  /// The way the items follow each other.
  final Axis axis;

  @override
  State<GlidingMarker> createState() => _GlidingMarkerState();
}

class _GlidingMarkerState extends State<GlidingMarker>
    with SingleTickerProviderStateMixin {
  // Both edges run inside the same movement: the first is there well before
  // its end, the second leaves a little after its start.
  static const _lead = Interval(0, 0.65);
  static const _tail = Interval(0.25, 1);

  late final AnimationController _glide = AnimationController(
    vsync: this,
    value: 1,
  );
  Rect? _from;
  Size? _size;

  @override
  void didUpdateWidget(GlidingMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    final size = _size;
    _from = size == null ? null : _markOf(oldWidget, size);
    _glide.value = 0;
    _glide.animateTo(1, duration: AppMotion.of(context).normal).ignore();
  }

  @override
  void dispose() {
    _glide.dispose();
    super.dispose();
  }

  Rect? _markOf(GlidingMarker marker, Size size) {
    final to = marker.places(size)[marker.selected];
    final from = _from;
    if (to == null || from == null || _glide.value == 1) return to;
    final curve = AppMotion.of(context).curve;
    final lead = curve.transform(_lead.transform(_glide.value));
    final tail = curve.transform(_tail.transform(_glide.value));
    final (left, top, right, bottom) = switch (marker.axis) {
      Axis.horizontal when to.center.dx >= from.center.dx => (
        tail,
        lead,
        lead,
        lead,
      ),
      Axis.horizontal => (lead, lead, tail, lead),
      Axis.vertical when to.center.dy >= from.center.dy => (
        lead,
        tail,
        lead,
        lead,
      ),
      Axis.vertical => (lead, lead, lead, tail),
    };
    double along(double a, double b, double t) => a + (b - a) * t;
    return Rect.fromLTRB(
      along(from.left, to.left, left),
      along(from.top, to.top, top),
      along(from.right, to.right, right),
      along(from.bottom, to.bottom, bottom),
    );
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size.infinite,
      painter: _MarkPainter(
        glide: _glide,
        markIn: (size) => _markOf(widget, _size = size),
        color: widget.color,
        radius: widget.radius,
      ),
    ),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter({
    required Animation<double> glide,
    required this.markIn,
    required this.color,
    required this.radius,
  }) : super(repaint: glide);

  final Rect? Function(Size size) markIn;
  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final mark = markIn(size);
    if (mark != null) {
      canvas.drawRRect(radius.toRRect(mark), Paint()..color = color);
    }
  }

  // Built again only when the group is, and its places may differ then.
  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => true;
}
