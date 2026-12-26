import 'package:equatable/equatable.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// What is said next to the name of a branch that stands on another one.
final class StackMark extends Equatable {
  const StackMark({
    required this.parent,
    this.step,
    this.isBehind = false,
    this.missing,
  });

  final String parent;

  /// Its place in the stack, 1 on the trunk; null for a branch that is alone
  /// on its parent.
  final int? step;

  /// The parent has commits this branch lacks.
  final bool isBehind;

  /// How many, or null when git cannot count them.
  final int? missing;

  /// In a few letters.
  String get behindWords => missing == null ? 'behind' : '$missing behind';

  /// In full.
  String get words => [
    if (step case final step?)
      'Number $step of its stack, on $parent'
    else
      'On $parent',
    if (isBehind)
      switch (missing) {
        null => 'behind it',
        1 => '1 commit behind it',
        final missing => '$missing commits behind it',
      },
  ].join(', ');

  @override
  List<Object?> get props => [parent, step, isBehind, missing];
}

/// The marks of the local branches that have a parent, by name.
final stackMarksProvider = Provider.autoDispose
    .family<Map<String, StackMark>, RepoLocation>((ref, repo) {
      final parents = ref.watch(branchParentsProvider(repo)).value;
      if (parents == null) return const {};
      final behind = ref.watch(behindParentProvider(repo)).value ?? const {};
      final stacked = {
        for (final stack in parents.stacks) ...stack.branches,
      };
      return {
        for (final branch in parents.children)
          branch: StackMark(
            parent: parents[branch]!.name,
            step: stacked.contains(branch)
                ? parents.under(branch).length
                : null,
            isBehind: behind.containsKey(branch),
            missing: behind[branch],
          ),
      };
    });

/// One segment of the line of a stack, with the stop of a branch. It is drawn
/// a little past its box, to meet the segments of the rows next to it.
class StackSegment extends StatelessWidget {
  const StackSegment({
    required this.isLast,
    this.isFirst = false,
    this.filled = false,
    super.key,
  });

  static const double width = 14;

  /// Nothing under it is part of the stack.
  final bool isLast;

  /// The line comes from above, unless this is where the drawing starts.
  final bool isFirst;

  /// Fills the stop, for the current branch.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SizedBox(
      width: width,
      height: double.infinity,
      child: CustomPaint(
        painter: _SegmentPainter(
          line: palette.fg3,
          ground: filled ? palette.fg0 : palette.bg1,
          stop: palette.fg0,
          isFirst: isFirst,
          isLast: isLast,
        ),
      ),
    );
  }
}

class _SegmentPainter extends CustomPainter {
  const _SegmentPainter({
    required this.line,
    required this.ground,
    required this.stop,
    required this.isFirst,
    required this.isLast,
  });

  final Color line;
  final Color ground;
  final Color stop;
  final bool isFirst;
  final bool isLast;

  /// Padding and hairline of the row around the segment.
  static const double _past = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    canvas
      ..drawLine(
        Offset(center.dx, isFirst ? center.dy : -_past),
        Offset(center.dx, isLast ? center.dy : size.height + _past),
        Paint()
          ..color = line
          ..strokeWidth = 3,
      )
      ..drawCircle(center, 4, Paint()..color = ground)
      ..drawCircle(
        center,
        4,
        Paint()
          ..color = stop
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
  }

  @override
  bool shouldRepaint(_SegmentPainter old) =>
      line != old.line ||
      ground != old.ground ||
      stop != old.stop ||
      isFirst != old.isFirst ||
      isLast != old.isLast;
}
