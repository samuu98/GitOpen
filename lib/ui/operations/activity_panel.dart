import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The operations of this session, with what git said about each.
class ActivityPanel extends ConsumerWidget {
  const ActivityPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ops = ref.watch(operationsProvider);
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: spacing.panel,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Activity',
                  style: AppTypography.of(
                    context,
                  ).title.copyWith(color: palette.fg0),
                ),
              ),
              AppButton.secondary(
                label: 'Clear completed',
                onPressed: ops.isEmpty
                    ? null
                    : () => ref
                          .read(operationsProvider.notifier)
                          .clearCompleted(),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: palette.border),
        Expanded(
          child: ops.isEmpty
              ? const AppEmptyState(
                  icon: Icons.done_all,
                  title: 'Nothing has run yet',
                )
              : ListView.builder(
                  itemCount: ops.length,
                  itemBuilder: (_, i) => _Row(op: ops[i]),
                ),
        ),
      ],
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({required this.op});
  final RunningOperation op;
  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final radii = AppRadii.of(context);
    final op = widget.op;
    IconData icon;
    Color color;
    switch (op.status) {
      case OperationStatus.running:
      case OperationStatus.pending:
        icon = Icons.refresh;
        color = palette.accentRemote;
      case OperationStatus.success:
        icon = Icons.check_circle;
        color = palette.accentCurrent;
      case OperationStatus.failed:
        icon = Icons.error;
        color = palette.accentErr;
      case OperationStatus.cancelled:
        icon = Icons.block;
        color = palette.fg2;
    }
    return InkWell(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: spacing.md,
          vertical: spacing.xs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 14, color: color),
                SizedBox(width: spacing.sm),
                Expanded(
                  child: Text(
                    op.label,
                    style: AppTypography.of(
                      context,
                    ).body.copyWith(color: palette.fg0),
                  ),
                ),
                Text(
                  op.startedAt.toLocal().toString().substring(11, 19),
                  style: AppTypography.of(
                    context,
                  ).caption.copyWith(color: palette.fg2),
                ),
              ],
            ),
            if (_expanded && op.stderrTail.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: spacing.xs, left: 22),
                child: Container(
                  padding: EdgeInsets.all(spacing.sm),
                  decoration: BoxDecoration(
                    color: palette.bg2,
                    borderRadius: radii.rowRadius,
                  ),
                  child: Text(
                    op.stderrTail.join('\n'),
                    style: AppTypography.of(
                      context,
                    ).monoSmall.copyWith(color: palette.fg2),
                  ),
                ),
              ),
            if (_expanded && op.errorMessage != null)
              Padding(
                padding: EdgeInsets.only(top: spacing.xs, left: 22),
                child: Text(
                  op.errorMessage!,
                  style: AppTypography.of(
                    context,
                  ).caption.copyWith(color: palette.accentErr),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
