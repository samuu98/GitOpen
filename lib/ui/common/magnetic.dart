import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Leans its [child] towards the pointer over it, 4 px at most, and lets it
/// spring back. The label of a button inside leans 2 px more. It stays still
/// while off, without a pointer, and with reduced motion.
class Magnetic extends StatefulWidget {
  const Magnetic({required this.child, super.key, this.enabled = true});

  final bool enabled;
  final Widget child;

  static const double reach = 4;
  static const double labelReach = 2;

  @override
  State<Magnetic> createState() => _MagneticState();
}

class _MagneticState extends State<Magnetic>
    with SingleTickerProviderStateMixin {
  static const _spring = SpringDescription(
    mass: 1,
    stiffness: 420,
    damping: 24,
  );

  /// Runs past 1 when the spring overshoots.
  late final AnimationController _way = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );

  /// From and to, each side from -1 to 1.
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;

  Offset get _lean => Offset.lerp(_from, _to, _way.value)!;

  void _leanTo(Offset to) {
    if (to == _to) return;
    _from = _lean;
    _to = to;
    final motion = AppMotion.of(context);
    if (motion.fast == Duration.zero) {
      _way.value = 1;
      return;
    }
    if (to == Offset.zero) {
      unawaited(_way.animateWith(SpringSimulation(_spring, 0, 1, 0)));
    } else {
      _way.value = 0;
      unawaited(_way.animateTo(1, duration: motion.fast, curve: motion.curve));
    }
  }

  void _follow(Offset pointer) {
    if (!widget.enabled || AppMotion.of(context).fast == Duration.zero) return;
    final size = context.size!;
    double side(double at, double length) =>
        ((at / length) * 2 - 1).clamp(-1.0, 1.0);
    _leanTo(
      Offset(side(pointer.dx, size.width), side(pointer.dy, size.height)),
    );
  }

  @override
  void didUpdateWidget(Magnetic oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _leanTo(Offset.zero);
  }

  @override
  void dispose() {
    _way.dispose();
    super.dispose();
  }

  @override
  // The region does not move with the button, or it would run after it.
  Widget build(BuildContext context) => MouseRegion(
    onHover: (event) => _follow(event.localPosition),
    onExit: (_) => _leanTo(Offset.zero),
    child: _Lean(
      way: _way,
      of: () => _lean,
      child: _Leaning(
        reach: Magnetic.reach,
        way: _way,
        of: () => _lean,
        child: widget.child,
      ),
    ),
  );
}

/// The part of a [Magnetic] button that leans a little more.
class MagneticLabel extends StatelessWidget {
  const MagneticLabel({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final lean = context.dependOnInheritedWidgetOfExactType<_Lean>();
    if (lean == null) return child;
    return _Leaning(
      reach: Magnetic.labelReach,
      way: lean.way,
      of: lean.of,
      child: child,
    );
  }
}

class _Lean extends InheritedWidget {
  const _Lean({required this.way, required this.of, required super.child});

  final Animation<double> way;
  final ValueGetter<Offset> of;

  @override
  bool updateShouldNotify(_Lean old) => way != old.way;
}

class _Leaning extends StatelessWidget {
  const _Leaning({
    required this.reach,
    required this.way,
    required this.of,
    required this.child,
  });

  final double reach;
  final Animation<double> way;
  final ValueGetter<Offset> of;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: way,
    builder: (context, child) {
      final lean = of() * reach;
      final far = lean.distance;
      return Transform.translate(
        offset: far > reach ? lean * (reach / math.max(far, 1)) : lean,
        child: child,
      );
    },
    child: child,
  );
}
