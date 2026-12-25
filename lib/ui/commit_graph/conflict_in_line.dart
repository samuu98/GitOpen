import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// The conflict open under the stop of the commit being prepared.
class ConflictInLine extends StatelessWidget {
  const ConflictInLine({required this.repo, super.key});
  final RepoLocation repo;

  /// Below this it takes the room of the rows under it too.
  static const _comfortable = 560.0;

  /// Rows of history that stay in sight under it.
  static const _rowsBelow = 2;

  /// What is left of a window [viewport] high below the row of the stop.
  static double heightIn(BuildContext context, double viewport) {
    final spacing = AppSpacing.of(context);
    final row = spacing.graph.rowHeight;
    final all = math.max<double>(0, viewport - spacing.sm - row);
    final some = all - _rowsBelow * row - spacing.sm;
    return some >= MediaQuery.textScalerOf(context).scale(_comfortable)
        ? some
        : all;
  }

  /// From the left edge of the list: what it holds starts where the messages
  /// do, and its margin is under the map.
  static double leftIn(BuildContext context, GraphLayout layout) =>
      math.max(0, layout.graphWidth - AppSpacing.of(context).xl);

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ConflictResolutionPanel(repo: repo, inGraph: true),
  );
}
