import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Leans a control a little towards the pointer on it. The pointer alone does
/// it: the keyboard leaves the control where it is, and so does reduced
/// motion.
class Magnetic extends StatefulWidget {
  const Magnetic({required this.builder, this.enabled = true, super.key});

  final bool enabled;

  /// Draws the control, with how much further its label goes.
  final Widget Function(BuildContext context, Offset label) builder;

  /// The furthest the control goes, and its label from there.
  static const reach = 4.0;
  static const labelReach = 2.0;

  @override
  State<Magnetic> createState() => _MagneticState();
}

class _MagneticState extends State<Magnetic> {
  /// From -1 to 1 on each side of the middle.
  Offset _pull = Offset.zero;

  void _follow(PointerEvent event) {
    final size = context.size;
    if (size == null || size.isEmpty) return;
    final half = size.center(Offset.zero);
    final from = event.localPosition - half;
    final pull = Offset(from.dx / half.dx, from.dy / half.dy);
    _set(pull.distance > 1 ? pull / pull.distance : pull);
  }

  void _set(Offset pull) {
    if (pull != _pull) setState(() => _pull = pull);
  }

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    final still = !widget.enabled || motion.normal == Duration.zero;
    return MouseRegion(
      onHover: still ? null : _follow,
      onExit: (_) => _set(Offset.zero),
      child: TweenAnimationBuilder<Offset>(
        tween: Tween(end: still ? Offset.zero : _pull),
        duration: motion.normal,
        curve: _pull == Offset.zero ? Curves.easeOutBack : motion.curve,
        builder: (context, pull, _) => Transform.translate(
          offset: pull * Magnetic.reach,
          child: widget.builder(context, pull * Magnetic.labelReach),
        ),
      ),
    );
  }
}
