import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/shell/refresh_shown.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/changes_sheet.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';
import 'package:gitopen/ui/working_copy/flight.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// Changes: every changed file on the left, the commit being built on the
/// right with the ones that wait to be pushed under it.
class WorkingCopyPanel extends ConsumerStatefulWidget {
  const WorkingCopyPanel({required this.repo, super.key});
  final RepoLocation repo;

  @override
  ConsumerState<WorkingCopyPanel> createState() => _WorkingCopyPanelState();
}

class _WorkingCopyPanelState extends ConsumerState<WorkingCopyPanel> {
  final GlobalKey _landing = GlobalKey();

  @override
  void initState() {
    super.initState();
    _readAgain();
  }

  @override
  void didUpdateWidget(WorkingCopyPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repo.id != widget.repo.id) _readAgain();
  }

  /// What the window knew may be older than what other programs did since.
  void _readAgain() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final status = repoStatusProvider(widget.repo);
    if (!ref.read(status).isLoading) ref.invalidate(status);
  });

  static const _gap = 18.0;
  static const _boxWidth = 392.0;
  static const _leastBoxWidth = 300.0;

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    return ColoredBox(
      color: AppPalette.of(context).bg2,
      child: Column(
        children: [
          Expanded(
            child: FlightLayer(
              key: ValueKey(repo.id),
              target: _landing,
              builder: (context, inFlight, onTaken) => LayoutBuilder(
                builder: (context, constraints) {
                  final gap = constraints.maxWidth < 900 ? 12.0 : _gap;
                  final box = (constraints.maxWidth * .4).clamp(
                    math.min(_leastBoxWidth, constraints.maxWidth / 2),
                    _boxWidth,
                  );
                  return Padding(
                    padding: EdgeInsets.all(gap),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _Paper(child: _sheet(onTaken)),
                        ),
                        SizedBox(width: gap),
                        SizedBox(
                          width: box.toDouble(),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  clipBehavior: Clip.none,
                                  children: [
                                    _Paper(
                                      child: CommitBox(
                                        repo: repo,
                                        inFlight: inFlight,
                                        landing: _landing,
                                      ),
                                    ),
                                    // Next to the commits it is about.
                                    Align(
                                      alignment: Alignment.bottomRight,
                                      child: AdditionCard(repo: repo),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(height: gap),
                              _Paper(
                                child: Consumer(
                                  builder: (context, ref, _) => CommitChain(
                                    repo: repo,
                                    level: _level(ref, inFlight),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          const _KeyHints(),
        ],
      ),
    );
  }

  Widget _sheet(ValueChanged<TakenRows> onTaken) {
    final repo = widget.repo;
    final (:hasValue, :failure) = ref.watch(
      changesProvider(
        repo,
      ).select((c) => (hasValue: c.hasValue, failure: c.error)),
    );
    // What waits for the status does not fail while the status is tried again.
    final error =
        failure ??
        ref.watch(repoStatusProvider(widget.repo).select((s) => s.error));
    if (error != null) {
      return AppErrorState(
        message: 'Failed to load the changes',
        detail: '$error',
        onRetry: () => ref.invalidate(repoStatusProvider(widget.repo)),
      );
    }
    return SkeletonHandoff(
      skeleton: const SkeletonList(rowHeight: 10),
      child: !hasValue
          ? null
          : ref.watch(shownFilesProvider(repo).select((f) => f.isEmpty))
          ? AppEmptyState(
              icon: Icons.check_circle_outline,
              title: 'Working tree clean',
              message: 'There are no changes to commit.',
              actionIcon: Icons.refresh,
              actionLabel: 'Refresh',
              onAction: () => refreshShown(ref, repo),
            )
          : ChangesSheet(repo: repo, onTaken: onTaken),
    );
  }

  /// The share of the changed lines that is taken and has landed.
  double _level(WidgetRef ref, Set<InFlight> inFlight) {
    final repo = widget.repo;
    double share(int taken, int all) => all == 0 ? 0 : math.max(0, taken) / all;
    if (inFlight.isEmpty) {
      return ref.watch(
        takenShareProvider(repo).select((s) => share(s.taken, s.all)),
      );
    }
    var (:all, :taken) = ref.watch(takenShareProvider(repo));
    for (final (path, line) in inFlight) {
      final file = line != null
          ? null
          : ref
                .read(shownFilesProvider(repo))
                .where((file) => file.path == path)
                .firstOrNull;
      taken -= file == null
          ? 1
          : ref.read(stagingProvider(repo)).shareOf(file).taken;
    }
    return share(taken, all);
  }
}

/// A sheet of paper on the desk of the view.
class _Paper extends StatelessWidget {
  const _Paper({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final radius = AppRadii.of(context).panelRadius;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.bg1,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: palette.shadow.withValues(alpha: .08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Material(type: MaterialType.transparency, child: child),
      ),
    );
  }
}

/// What the keys do here.
class _KeyHints extends ConsumerWidget {
  const _KeyHints();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).meta.copyWith(color: palette.fg2);
    final key = style.copyWith(fontWeight: FontWeight.w700);
    final commit = ref.watch(
      appSettingsProvider.select((s) => s.keybindings['commit']),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(top: BorderSide(color: palette.border)),
      ),
      width: double.infinity,
      child: Text.rich(
        TextSpan(
          children: [
            for (final (keys, what) in [
              ('Space', 'take a line'),
              ('Ctrl+Space', 'take one side of a replaced line'),
              ('Shift+Space', 'take the block'),
              if (commit != null) (shortcutLabel(commit), 'commit'),
              ('Drag', 'what is taken onto a commit to add it there'),
            ]) ...[
              TextSpan(text: keys, style: key),
              TextSpan(text: ' $what      '),
            ],
          ],
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}
