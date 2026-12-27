import 'package:flutter/material.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The silhouette of History while it loads: rows and columns where they will
/// be, along a single line.
class GraphSkeleton extends StatelessWidget {
  const GraphSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final metrics = spacing.graph;
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = GraphLayout.fit(
          metrics: metrics,
          maxLane: 0,
          panelWidth: constraints.maxWidth,
          windowWidth: MediaQuery.sizeOf(context).width,
        );
        return SkeletonPulse(
          child: ListView.builder(
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(vertical: spacing.sm),
            itemExtent: metrics.rowHeight,
            itemBuilder: (context, i) => _row(context, i, layout),
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, int i, GraphLayout layout) {
    final color = AppPalette.of(context).bg4;
    final spacing = AppSpacing.of(context);
    final metrics = spacing.graph;
    Widget cell(double width, Widget child) => Padding(
      padding: EdgeInsets.only(left: spacing.md),
      child: SizedBox(
        width: width,
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    );
    return Stack(
      children: [
        Positioned(
          left: metrics.lanePad - metrics.lineWidth / 2,
          top: i == 0 ? metrics.rowHeight / 2 : 0,
          bottom: 0,
          width: metrics.lineWidth,
          child: ColoredBox(color: color),
        ),
        Positioned(
          left: metrics.lanePad - metrics.stopRadius,
          top: metrics.rowHeight / 2 - metrics.stopRadius,
          child: Container(
            width: metrics.stopRadius * 2,
            height: metrics.stopRadius * 2,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
        Padding(
          padding: CommitRow.paddingOf(layout),
          child: Row(
            children: [
              Flexible(
                child: SizedBox(
                  width: CommitRow.maxSubjectWidth,
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor:
                        SkeletonList.widths[i % SkeletonList.widths.length] *
                        0.8,
                    child: const SkeletonBar(),
                  ),
                ),
              ),
              cell(
                CommitRow.authorWidth(layout),
                Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    if (layout.showAuthorName) ...[
                      SizedBox(width: spacing.sm),
                      const SkeletonBar(width: 56),
                    ],
                  ],
                ),
              ),
              if (layout.showSha)
                cell(CommitRow.shaWidth, const SkeletonBar(width: 52)),
              cell(CommitRow.timeWidth(context), const SkeletonBar(width: 48)),
            ],
          ),
        ),
      ],
    );
  }
}
