import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/repo_overview_reader.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart'
    show StoppedOperation;
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

final _operationStepProvider = FutureProvider.autoDispose
    .family<OperationStep?, RepoLocation>((ref, repo) {
      ref.watch(repoStateProvider(repo));
      return ref.watch(repoOverviewReaderProvider).operationStep(repo);
    });

const double footHeight = 26;

/// The foot of the window: where the current branch stands, in words.
class StatusBar extends ConsumerStatefulWidget {
  const StatusBar({required this.repo, this.onFreeSpace, super.key});

  /// Null while no repository is open: the foot is empty then.
  final RepoLocation? repo;
  final ValueChanged<Rect>? onFreeSpace;

  @override
  ConsumerState<StatusBar> createState() => _StatusBarState();
}

class _StatusBarState extends ConsumerState<StatusBar> {
  final _left = GlobalKey();
  final _right = GlobalKey();

  /// Moves "last fetch 2 min ago" on.
  late final Timer _minutes;

  @override
  void initState() {
    super.initState();
    _minutes = Timer.periodic(
      const Duration(minutes: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _minutes.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final repo = widget.repo;
    final content = repo == null ? const SizedBox.shrink() : _content(repo);
    return Container(
      height: footHeight,
      padding: EdgeInsets.symmetric(horizontal: AppSpacing.of(context).md),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: LayoutBuilder(
        builder: (context, room) {
          if (widget.onFreeSpace != null) {
            // Text may grow without the window changing size.
            MediaQuery.textScalerOf(context);
            final inset = AppSpacing.of(context).md;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !context.mounted) return;
              final left = _left.currentContext?.size?.width ?? 0;
              final right = _right.currentContext?.size?.width ?? 0;
              widget.onFreeSpace?.call(
                Rect.fromLTWH(
                  inset + left,
                  0,
                  room.maxWidth - left - right,
                  footHeight,
                ),
              );
            });
          }
          return content;
        },
      ),
    );
  }

  void _showConflict() {
    showView(ref, MainView.graph);
    ref.read(scrollRequestProvider.notifier).show(widget.repo!.id, stopSha);
  }

  Widget _content(RepoLocation repo) {
    final palette = AppPalette.of(context);
    final words = AppTypography.of(
      context,
    ).meta.copyWith(color: palette.fg2, height: 1);
    final status = ref.watch(repoStatusProvider(repo)).value;
    if (status == null) return const SizedBox.shrink();
    final current = ref
        .watch(branchesProvider(repo))
        .value
        ?.where((b) => b.isCurrent)
        .firstOrNull;
    final operation = operationInWords(
      ref.watch(repoStateProvider(repo)).value,
      ref.watch(_operationStepProvider(repo)).value,
    );
    final stopped = operation == null
        ? null
        : ref.watch(stoppedOperationProvider(repo)).value;
    final merged = stopped?.op == InProgressOp.merge ? stopped?.name : null;
    final lastFetch = ref.watch(lastFetchProvider(repo)).value;
    final changed = status.changedFileCount;
    final line = ref.watch(headLineColorProvider(repo.id));
    final waiting = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: palette.warnBg,
        borderRadius: AppRadii.of(context).signRadius,
      ),
      child: Text(
        [
          [operation ?? 'Files in conflict', ?merged].join(' '),
          ?_solvedInWords(
            status,
            stopped,
            stopped == null ? 0 : ref.watch(readyConflictCountProvider(repo)),
          ),
        ].join(', '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: words.copyWith(
          color: palette.accentWarn,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Row(
            key: _left,
            mainAxisSize: MainAxisSize.min,
            spacing: 18,
            children: [
              if (operation != null || status.hasConflicts)
                Flexible(
                  child: status.hasConflicts
                      ? AppInteractiveSurface(
                          tooltip: 'Show the conflict in History',
                          alignment: null,
                          borderRadius: AppRadii.of(context).signRadius,
                          onTap: _showConflict,
                          child: (context, _) => waiting,
                        )
                      : waiting,
                ),
              if (status.currentBranch case final branch?
                  when !status.isDetached)
                Flexible(
                  child: Text(
                    branch,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: words.copyWith(
                      fontWeight: FontWeight.w700,
                      color: _readable(
                        line == null
                            ? palette.accentCurrent
                            : palette.lanePalette[line %
                                  palette.lanePalette.length],
                        palette,
                      ),
                    ),
                  ),
                ),
              if (operation == null)
                Flexible(
                  child: Text(
                    _pendingInWords(status, current),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: words,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 18),
        Text(
          [
            switch (changed) {
              0 => 'Everything saved',
              1 => '1 file changed',
              _ => '$changed files changed',
            },
            if (lastFetch != null)
              'last fetch ${relativeTime(lastFetch, DateTime.now())}',
          ].join(', '),
          key: _right,
          style: words,
        ),
      ],
    );
  }
}

/// What waits between the branch and its remote.
String _pendingInWords(RepoStatus status, Branch? current) {
  if (status.isDetached) {
    return 'Detached at ${status.headSha?.short() ?? 'an unknown commit'}';
  }
  if (current == null) return 'No commits yet';
  if (status.isUpstreamGone) return 'Upstream gone';
  if (current.upstreamFullName == null) return 'No upstream';
  return switch ((status.ahead, status.behind)) {
    (0, 0) => 'Nothing to push or pull',
    (final ahead, 0) => '${commitsInWords(ahead)} to push',
    (0, final behind) => '${commitsInWords(behind)} to pull',
    (final ahead, final behind) =>
      '${commitsInWords(ahead)} to push, $behind to pull',
  };
}

/// "Rebasing, step 2 of 5", or null with no [operation] in progress.
String? operationInWords(InProgressOp? operation, OperationStep? step) {
  final name = switch (operation) {
    null || InProgressOp.none => null,
    InProgressOp.merge => 'Merging',
    InProgressOp.cherryPick => 'Cherry-picking',
    InProgressOp.rebase => 'Rebasing',
    InProgressOp.revert => 'Reverting',
    InProgressOp.bisect => 'Bisecting',
  };
  return name == null || step == null
      ? name
      : '$name, step ${step.current} of ${step.total}';
}

/// "1 of 2 files solved", while one is still in conflict.
String? _solvedInWords(
  RepoStatus status,
  StoppedOperation? stopped,
  int ready,
) {
  final left = status.entries
      .where((entry) => entry.workingTreeState == WorkingFileState.conflicted)
      .length;
  if (stopped == null || left == 0) return null;
  final solved = stopped.resolved.length;
  return '${solved + ready} of ${solved + left} files solved';
}

/// [line], moved towards the ink of the text until it reads on the foot: the
/// lines of the graph need less contrast than words do.
Color _readable(Color line, AppPalette palette) {
  final ground = palette.bg2.computeLuminance();
  for (var ink = 0.0; ink < 1; ink += 0.1) {
    final color = Color.lerp(line, palette.fg0, ink)!;
    final tone = color.computeLuminance();
    final contrast = tone > ground
        ? (tone + 0.05) / (ground + 0.05)
        : (ground + 0.05) / (tone + 0.05);
    if (contrast >= 4.5) return color;
  }
  return palette.fg0;
}
