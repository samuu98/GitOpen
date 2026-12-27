import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/measured_height.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/changes_sheet.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';
import 'package:gitopen/ui/working_copy/flight.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/taken_lines.dart';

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
  double _header = 0;
  double _footer = 0;
  double _chain = 70;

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
    final clean = ref.watch(
      changesProvider(repo).select(
        (c) => !c.hasError && (c.value?.isEmpty ?? false),
      ),
    ) && ref.watch(shownFilesProvider(repo).select((f) => f.isEmpty));
    if (clean &&
        !ref.watch(
          commitDraftsProvider.select((d) => d[repo.id.value]?.amend ?? false),
        )) {
      return _clean(context);
    }
    return ColoredBox(
      color: AppPalette.of(context).bg2,
      child: Column(
        children: [
          Expanded(
            child: FlightLayer(
              key: ValueKey(repo.id),
              target: _landing,
              repo: repo,
              builder: (context, onTaken) => LayoutBuilder(
                builder: (context, constraints) {
                  final gap = constraints.maxWidth < 900 ? 8.0 : _gap;
                  final showChain =
                      constraints.maxHeight - 3 * gap - _chain >=
                      _header + 1 + TakenLines.minimumHeight(context) + _footer;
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
                          child: _Paper(
                            child: clean ? _sentence(context) : _sheet(onTaken),
                          ),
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
                                        landing: _landing,
                                        onHeader: (h) =>
                                            setState(() => _header = h),
                                        onFooter: (h) =>
                                            setState(() => _footer = h),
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
                              if (showChain) ...[
                                SizedBox(height: gap),
                                MeasuredHeight(
                                  onHeight: (h) => setState(() => _chain = h),
                                  child: _Paper(
                                    child: Consumer(
                                      builder: (context, ref, _) => CommitChain(
                                        repo: repo,
                                        level: _level(ref),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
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

  Widget _sentence(BuildContext context) => Center(
    child: Text(
      'There are no changes to commit.',
      textAlign: TextAlign.center,
      style: AppTypography.of(context).body.copyWith(
        color: AppPalette.of(context).fg2,
      ),
    ),
  );

  Widget _clean(BuildContext context) {
    final repo = widget.repo;
    final palette = AppPalette.of(context);
    final head = ref.watch(repoStatusProvider(repo)).value?.headSha;
    final chain = ref.watch(unpushedProvider(repo));
    final subject = head != null &&
            (chain.hasValue || chain.hasError) &&
            chain.value?.commits.firstOrNull?.sha != head
        ? ref.watch(headSubjectProvider(repo)).value
        : null;
    return ColoredBox(
      color: palette.bg2,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(_gap),
          child: SizedBox(
            width: _boxWidth,
            child: Column(
              spacing: _gap,
              children: [
                _sentence(context),
                if (subject != null && subject.isNotEmpty)
                  Text(
                    subject,
                    textAlign: TextAlign.center,
                    style: AppTypography.of(context).bodyStrong.copyWith(
                      color: palette.fg0,
                    ),
                  ),
                _Paper(child: CommitChain(repo: repo, level: 0)),
                if (head != null)
                  AppButton.secondary(
                    compact: true,
                    label: 'Amend the last commit',
                    onPressed: () => focusCommitMessage(ref, repo, amend: true),
                  ),
              ],
            ),
          ),
        ),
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
      child: hasValue ? ChangesSheet(repo: repo, onTaken: onTaken) : null,
    );
  }

  double _level(WidgetRef ref) => ref.watch(
    takenShareProvider(widget.repo).select(
      (s) => s.all == 0 ? 0.0 : s.taken / s.all,
    ),
  );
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
