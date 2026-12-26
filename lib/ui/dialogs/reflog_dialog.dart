import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/reflog_entry.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Read-only HEAD reflog viewer. Clicking an entry reveals that commit in
/// the graph (when it is still reachable from a ref) and closes the dialog.
class ReflogDialog extends ConsumerStatefulWidget {
  const ReflogDialog({required this.repo, super.key});
  final RepoLocation repo;

  static Future<void> show(BuildContext context, RepoLocation repo) =>
      showDialog(
        context: context,
        builder: (_) => ReflogDialog(repo: repo),
      );

  @override
  ConsumerState<ReflogDialog> createState() => _ReflogDialogState();
}

class _ReflogDialogState extends ConsumerState<ReflogDialog> {
  static const double _height = 380;
  static const double _selectorWidth = 96;
  static const double _shaWidth = 72;

  // Created once so a rebuild doesn't re-run `git reflog` (the FutureBuilder
  // anti-pattern documented in providers.dart).
  late final Future<List<ReflogEntry>> _future = ref
      .read(gitReadOperationsProvider)
      .getReflog(widget.repo);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return AppDialog(
      title: 'Reflog',
      subtitle: 'Where HEAD has been — useful to recover lost commits',
      width: AppDialog.wide,
      content: SizedBox(
        height: _height,
        child: FutureBuilder<List<ReflogEntry>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const AppLoadingState.list(rows: 10);
            }
            if (snap.hasError) {
              return AppErrorState(
                message: 'Could not read the reflog',
                detail: '${snap.error}',
              );
            }
            final entries = snap.data ?? const <ReflogEntry>[];
            if (entries.isEmpty) {
              return const AppEmptyState(
                icon: Icons.history,
                title: 'Nothing here yet',
                message: 'Every place HEAD goes to is listed here.',
              );
            }
            return ListView.builder(
              itemCount: entries.length,
              itemBuilder: (context, i) {
                final e = entries[i];
                return AppInteractiveSurface(
                  semanticLabel: '${e.selector}, ${e.message}',
                  padding: spacing.compactRow,
                  onTap: () {
                    revealCommit(ref, widget.repo, e.sha);
                    Navigator.pop(context);
                  },
                  child: (context, visual) => Row(
                    children: [
                      SizedBox(
                        width: _selectorWidth,
                        child: Text(
                          e.selector,
                          style: AppTypography.of(
                            context,
                          ).monoSmall.copyWith(color: palette.fg2),
                        ),
                      ),
                      SizedBox(
                        width: _shaWidth,
                        child: Text(
                          e.sha.short(),
                          style: AppTypography.of(
                            context,
                          ).monoSmall.copyWith(color: palette.accentRemote),
                        ),
                      ),
                      SizedBox(width: spacing.sm),
                      Expanded(
                        child: Text(
                          e.message,
                          overflow: TextOverflow.ellipsis,
                          style: typography.body.copyWith(color: palette.fg2),
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
      actions: [
        AppButton.secondary(
          label: 'Close',
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }
}
