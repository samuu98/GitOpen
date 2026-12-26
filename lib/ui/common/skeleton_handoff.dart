import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Content that loads. Most of the time it comes at once and nothing shows
/// before it; when it is late, its [skeleton] stands in for it, with the same
/// measures, and dissolves where the content takes its place. Content that
/// turns out taller than its skeleton grows into its size.
class SkeletonHandoff extends StatefulWidget {
  const SkeletonHandoff({
    required this.skeleton,
    required this.child,
    super.key,
  });

  final Widget skeleton;

  /// The content, or null while it loads.
  final Widget? child;

  @override
  State<SkeletonHandoff> createState() => _SkeletonHandoffState();
}

class _SkeletonHandoffState extends State<SkeletonHandoff>
    with SingleTickerProviderStateMixin {
  late final AnimationController _skeleton = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status.isDismissed && mounted) setState(() {});
    });
  Timer? _wait;
  bool _late = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(SkeletonHandoff oldWidget) {
    super.didUpdateWidget(oldWidget);
    _follow();
  }

  void _follow() {
    final motion = AppMotion.of(context);
    if (widget.child == null) {
      _wait ??= Timer(
        motion.indicatorDelay,
        () => setState(() {
          _late = true;
          _skeleton.value = 1;
        }),
      );
      return;
    }
    if (_wait == null) return;
    _wait!.cancel();
    _wait = null;
    if (motion.fast == Duration.zero) {
      _skeleton.value = 0;
    } else {
      unawaited(_skeleton.animateBack(0, duration: motion.fast));
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _skeleton.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    final motion = AppMotion.of(context);
    final content = Stack(
      fit: StackFit.passthrough,
      children: [
        child ?? const SizedBox.shrink(),
        if (!_skeleton.isDismissed)
          Positioned.fill(
            child: IgnorePointer(
              child: Semantics(
                label: child == null ? 'Loading' : null,
                child: ExcludeSemantics(
                  child: FadeTransition(
                    opacity: _skeleton,
                    child: widget.skeleton,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    if (!_late || motion.normal == Duration.zero) return content;
    return AnimatedSize(
      duration: motion.normal,
      curve: motion.curve,
      alignment: Alignment.topCenter,
      child: content,
    );
  }
}
