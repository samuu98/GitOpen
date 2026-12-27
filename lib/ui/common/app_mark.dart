import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The app mark: a line of stops with one branch. It draws itself when it
/// appears, and over again while [working].
class AppMark extends StatefulWidget {
  const AppMark({this.size = 22, this.working = false, super.key});

  final double size;
  final bool working;

  @override
  State<AppMark> createState() => _AppMarkState();
}

class _AppMarkState extends State<AppMark> with SingleTickerProviderStateMixin {
  late final AnimationController _drawn = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status.isCompleted && widget.working) _draw();
    });
  AppMotion? _motion;

  void _draw() {
    final cycle = widget.working ? _motion!.cycle : _motion!.startup;
    if (cycle == Duration.zero) {
      _drawn.value = 1;
    } else {
      _drawn.duration = cycle;
      unawaited(_drawn.forward(from: 0));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final previous = _motion;
    final motion = _motion = AppMotion.of(context);
    if (previous == null || motion.cycle == Duration.zero) _draw();
  }

  @override
  void didUpdateWidget(AppMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.working && !_drawn.isAnimating) _draw();
  }

  @override
  void dispose() {
    _drawn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return CustomPaint(
      size: Size.square(widget.size),
      painter: AppMarkPainter(
        drawn: _drawn.drive(CurveTween(curve: _motion!.curve)),
        line: palette.accentCurrent,
        branchStop: palette.accentTag,
      ),
    );
  }
}

/// Draws `assets/icon/app_icon.svg` without its ground, cropped to the lines.
/// A test keeps the two the same.
class AppMarkPainter extends CustomPainter {
  AppMarkPainter({
    required this.drawn,
    required this.line,
    required this.branchStop,
  }) : super(repaint: drawn);

  /// From 0, no line, to 1, both.
  final Animation<double> drawn;
  final Color line;
  final Color branchStop;

  /// The part of the icon the mark shows, in the units of the icon.
  static const viewBox = Rect.fromLTWH(11, 9.5, 81, 81);

  static final _trunk = Path()
    ..moveTo(36, 28)
    ..lineTo(36, 72);
  static final _branch = Path()
    ..moveTo(36, 68)
    ..cubicTo(36, 50, 67, 60, 67, 42);

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / viewBox.width)
      ..translate(-viewBox.left, -viewBox.top);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..color = line
      ..strokeWidth = 9;
    _drawPart(canvas, _trunk, const Interval(0, 0.45), stroke);
    _drawPart(canvas, _branch, const Interval(0.35, 1), stroke);
    stroke.strokeWidth = 7;
    canvas
      ..drawCircle(const Offset(36, 22), 9.5, stroke)
      ..drawCircle(const Offset(36, 78), 9.5, stroke)
      ..drawCircle(const Offset(67, 36), 9.5, stroke..color = branchStop);
  }

  void _drawPart(Canvas canvas, Path path, Interval when, Paint paint) {
    final part = when.transform(drawn.value);
    if (part == 0) return;
    for (final metric in path.computeMetrics()) {
      canvas.drawPath(metric.extractPath(0, metric.length * part), paint);
    }
  }

  @override
  bool shouldRepaint(AppMarkPainter old) =>
      old.line != line || old.branchStop != branchStop || old.drawn != drawn;
}
