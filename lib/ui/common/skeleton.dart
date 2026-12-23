import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Makes the bars of a placeholder breathe, so it reads as loading.
class SkeletonPulse extends StatefulWidget {
  const SkeletonPulse({required this.child, super.key});

  final Widget child;

  @override
  State<SkeletonPulse> createState() => _SkeletonPulseState();
}

class _SkeletonPulseState extends State<SkeletonPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    value: 0.5,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final period = AppMotion.of(context).cycle;
    if (period == Duration.zero) {
      _ctl.value = 0.5;
    } else if (!_ctl.isAnimating) {
      unawaited(_ctl.repeat(reverse: true, period: period));
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween<double>(begin: 0.35, end: 0.7).animate(
      CurvedAnimation(parent: _ctl, curve: Curves.easeInOut),
    ),
    child: widget.child,
  );
}

/// Stands for a piece of text or a sign.
class SkeletonBar extends StatelessWidget {
  const SkeletonBar({super.key, this.width, this.height = 10});

  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: AppPalette.of(context).bg4,
      borderRadius: AppRadii.of(context).controlRadius,
    ),
  );
}

/// A loading placeholder: a column of rounded grey bars that gently pulse,
/// shown in place of a bare spinner so the UI hints at the shape of the
/// content about to load (graph rows, sidebar entries, file lists).
///
/// One repeating opacity animation — no shimmer dependency. The row count
/// adapts to the available height so it never overflows a short panel.
class SkeletonList extends StatelessWidget {
  const SkeletonList({
    super.key,
    this.rows = 12,
    this.rowHeight = 12,
    this.gap = 12,
    this.padding = const EdgeInsets.all(16),
  });

  final int rows;
  final double rowHeight;
  final double gap;
  final EdgeInsets padding;

  // Deterministic pseudo-random widths so the bars read like varied content
  // without needing Random (unavailable in some contexts / breaks resume).
  static const widths = [0.9, 0.6, 0.75, 0.5, 0.85, 0.65, 0.7, 0.55];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Draw only as many bars as fit the available height — a fixed count
        // overflows a short panel. Fall back to [rows] when unbounded.
        final available = constraints.maxHeight - padding.vertical;
        final perRow = rowHeight + gap;
        final fit = available.isFinite
            ? ((available + gap) / perRow).floor()
            : rows;
        final count = fit.clamp(0, rows);
        return Padding(
          padding: padding,
          child: SkeletonPulse(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < count; i++) ...[
                  FractionallySizedBox(
                    widthFactor: widths[i % widths.length],
                    child: SkeletonBar(height: rowHeight),
                  ),
                  if (i != count - 1) SizedBox(height: gap),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
