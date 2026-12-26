import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// An on/off switch whose thumb stretches along its run with its speed and
/// settles round. To the keyboard and to screen readers it is the switch of
/// Material.
class AppSwitch extends StatefulWidget {
  const AppSwitch({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// What it turns on, for screen readers.
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  State<AppSwitch> createState() => _AppSwitchState();
}

class _AppSwitchState extends State<AppSwitch>
    with SingleTickerProviderStateMixin {
  static const Size _track = Size(36, 20);

  /// Critically damped: it arrives in about 200 ms and never swings back.
  static final SpringDescription _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 700,
  );

  /// From off, 0, to on, 1.
  late final AnimationController _position = AnimationController.unbounded(
    vsync: this,
    value: widget.value ? 1 : 0,
  );
  bool _focused = false;
  bool _hovered = false;

  @override
  void didUpdateWidget(AppSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) _run();
  }

  /// From where the thumb is, as fast as it already goes.
  void _run() {
    final target = widget.value ? 1.0 : 0.0;
    if (AppMotion.of(context).normal == Duration.zero) {
      _position.value = target;
      return;
    }
    _position
        .animateWith(
          SpringSimulation(
            _spring,
            _position.value,
            target,
            _position.velocity,
            snapToEnd: true,
          ),
        )
        .ignore();
  }

  void _toggle() => widget.onChanged(!widget.value);

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Semantics(
      label: widget.label,
      toggled: widget.value,
      enabled: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (shown) => setState(() => _focused = shown),
        onShowHoverHighlight: (shown) => setState(() => _hovered = shown),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: SizedBox(
            width: _track.width,
            height: AppSpacing.of(context).compactControlHeight,
            child: Center(
              child: CustomPaint(
                size: _track,
                painter: _SwitchPainter(
                  position: _position,
                  palette: palette,
                  radius: AppRadii.of(context).control,
                  focused: _focused,
                  hovered: _hovered,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The thumb of a switch at a point of its run: where it is and how far its
/// speed stretches it.
@visibleForTesting
Rect switchThumb(Size track, double position, double velocity) {
  const inset = 3.0;
  final side = track.height - 2 * inset;
  // The spring at its fastest makes about 10 runs a second.
  final stretch = side * 0.55 * math.min(velocity.abs() / 10, 1);
  final run = track.width - 2 * inset - side;
  final center = inset + side / 2 + run * position.clamp(0.0, 1.0);
  final left = math.max(inset, center - (side + stretch) / 2);
  final right = math.min(track.width - inset, center + (side + stretch) / 2);
  return Rect.fromLTRB(left, inset, right, track.height - inset);
}

class _SwitchPainter extends CustomPainter {
  _SwitchPainter({
    required this.position,
    required this.palette,
    required this.radius,
    required this.focused,
    required this.hovered,
  }) : super(repaint: position);

  final AnimationController position;
  final AppPalette palette;
  final double radius;
  final bool focused;
  final bool hovered;

  @override
  void paint(Canvas canvas, Size size) {
    final on = position.value.clamp(0.0, 1.0);
    final track = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    canvas
      ..drawRRect(
        track,
        Paint()
          ..color = Color.lerp(
            hovered ? palette.bg4 : palette.bg3,
            palette.accentCurrent,
            on,
          )!,
      )
      ..drawRRect(
        track.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Color.lerp(palette.fg3, palette.accentCurrent, on)!,
      );
    final thumb = switchThumb(size, position.value, position.velocity);
    canvas.drawRRect(
      RRect.fromRectAndRadius(thumb, Radius.circular(thumb.height / 2)),
      Paint()..color = Color.lerp(palette.fg2, palette.onAccentCurrent, on)!,
    );
    if (focused) {
      canvas.drawRRect(
        track.inflate(2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = palette.interactionFocusRing,
      );
    }
  }

  @override
  bool shouldRepaint(_SwitchPainter oldDelegate) =>
      palette != oldDelegate.palette ||
      radius != oldDelegate.radius ||
      focused != oldDelegate.focused ||
      hovered != oldDelegate.hovered;
}
