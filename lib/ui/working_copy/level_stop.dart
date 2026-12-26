import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The stop of the next commit. It fills with the share of the changed lines
/// that are taken: the level moves with one wave that dies down.
class LevelStop extends StatefulWidget {
  const LevelStop({required this.level, super.key});

  /// From 0 to 1.
  final double level;

  static const size = 28.0;

  @override
  State<LevelStop> createState() => _LevelStopState();
}

class _LevelStopState extends State<LevelStop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _wave = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 1,
  );
  late double _from = widget.level;

  double get _level =>
      _from +
      (widget.level - _from) * Curves.easeOutCubic.transform(_wave.value);

  @override
  void didUpdateWidget(LevelStop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.level == widget.level) return;
    _from =
        _from +
        (oldWidget.level - _from) * Curves.easeOutCubic.transform(_wave.value);
    if (AppMotion.of(context).normal == Duration.zero) {
      _wave.value = 1;
    } else {
      _wave.forward(from: 0).ignore();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final percent = (widget.level * 100).round();
    final label = 'Next commit: $percent% of the changed lines taken';
    return Tooltip(
      message: label,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _wave,
          builder: (context, _) => CustomPaint(
            size: const Size.square(LevelStop.size),
            painter: _LevelPainter(
              level: _level.clamp(0, 1),
              wave: _wave.value,
              color: palette.accentCurrent,
              paper: palette.bg1,
            ),
          ),
        ),
      ),
    );
  }
}

class _LevelPainter extends CustomPainter {
  const _LevelPainter({
    required this.level,
    required this.wave,
    required this.color,
    required this.paper,
  });
  final double level;

  /// How far the wave has come, 1 when it is still.
  final double wave;
  final Color color;
  final Color paper;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.5;
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - stroke / 2;
    final inside = Rect.fromCircle(center: center, radius: radius - stroke);
    canvas.drawCircle(center, radius, Paint()..color = paper);
    if (level > 0) {
      final rest = 1 - wave;
      final height = inside.height * .16 * rest * rest;
      final surface = inside.bottom - inside.height * level;
      final liquid = Path()..moveTo(inside.left, inside.bottom);
      for (var x = 0.0; x <= inside.width; x++) {
        final turn = x / inside.width * 2 * math.pi + wave * 4 * math.pi;
        liquid.lineTo(inside.left + x, surface + math.sin(turn) * height);
      }
      liquid
        ..lineTo(inside.right, inside.bottom)
        ..close();
      canvas
        ..save()
        ..clipPath(Path()..addOval(inside))
        ..drawPath(liquid, Paint()..color = color)
        ..restore();
    }
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
  }

  @override
  bool shouldRepaint(_LevelPainter old) =>
      old.level != level ||
      old.wave != wave ||
      old.color != color ||
      old.paper != paper;
}
