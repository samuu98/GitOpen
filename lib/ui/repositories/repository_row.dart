import 'dart:math';

import 'package:flutter/material.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/common/repository_path.dart';
import 'package:gitopen/ui/repositories/fetch_all.dart';
import 'package:gitopen/ui/repositories/missing_folder.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

/// The measures of the table for a width and a size of the text.
@immutable
class RepositoryColumns {
  factory RepositoryColumns.of(BuildContext context, double width) {
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final wide = width / scale >= 860;
    final whole = max(width, _least * scale);
    final count = (wide ? 84 : 62) * scale;
    final gap = wide ? 24.0 : 12.0;
    final words =
        whole -
        2 * (AppSpacing.of(context).lg + 1) -
        3 * (count + gap) -
        (wide ? 210 : 136) * scale;
    return RepositoryColumns._(
      width: whole,
      // In a very wide window the numbers stay near the names.
      name: min(words * 5 / 9, 560 * scale),
      branch: min(words * 4 / 9, 420 * scale),
      count: count,
      gap: gap,
      rowHeight: 32 * scale + 18,
      headingHeight: 16 * scale + 22,
    );
  }

  const RepositoryColumns._({
    required this.width,
    required this.name,
    required this.branch,
    required this.count,
    required this.gap,
    required this.rowHeight,
    required this.headingHeight,
  });

  /// Below this the table scrolls sideways.
  static const double _least = 540;

  final double width;
  final double name;
  final double branch;

  /// Each of the three numbers.
  final double count;
  final double gap;
  final double rowHeight;
  final double headingHeight;

  /// Name, branch, the three numbers and, in what is left, the fetch.
  Widget row({
    required Widget name,
    required Widget branch,
    required Widget counts,
    required Widget fetch,
    Widget? actions,
  }) => Row(
    children: [
      SizedBox(width: this.name, child: name),
      SizedBox(width: gap),
      if (actions != null) ...[
        Flexible(child: branch),
        SizedBox(width: gap),
        actions,
      ] else ...[
        SizedBox(width: this.branch, child: branch),
        SizedBox(width: gap),
        SizedBox(width: 3 * count, child: counts),
        SizedBox(width: gap),
        Expanded(child: fetch),
      ],
    ],
  );
}

/// What of a row the keys act on.
enum RowPart { row, changes, retry }

/// The parts [glance] and [fetch] give to a row, left to right.
List<RowPart> partsOf(RepoGlance? glance, RowFetch? fetch) => [
  RowPart.row,
  if (glance is RepoSeen && glance.changed > 0) RowPart.changes,
  if (fetch is FetchFailed) RowPart.retry,
];

/// One repository of the table.
class RepositoryRow extends StatelessWidget {
  const RepositoryRow({
    required this.repo,
    required this.glance,
    required this.fetch,
    required this.columns,
    required this.focused,
    required this.onOpen,
    required this.onChanges,
    required this.onRetry,
    super.key,
  });

  final RepoLocation repo;

  /// Null until it is read.
  final RepoGlance? glance;
  final RowFetch? fetch;
  final RepositoryColumns columns;

  /// The part that has the keys, if any.
  final RowPart? focused;
  final VoidCallback onOpen;
  final VoidCallback onChanges;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final glance = this.glance;
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final stands = (glance?.needsAttention ?? false) || fetch is FetchFailed;
    return Semantics(
      container: true,
      focused: focused == RowPart.row,
      child: AppInteractiveSurface(
        onTap: onOpen,
        semanticLabel: _inWords(),
        visualStates: _statesOf(RowPart.row),
        borderRadius: BorderRadius.zero,
        alignment: null,
        padding: EdgeInsets.symmetric(horizontal: AppSpacing.of(context).lg),
        child: (context, _) => columns.row(
          name: _TwoLines(
            tooltip: repo.path,
            first: Text(
              repo.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (stands ? typography.bodyStrong : typography.body)
                  .copyWith(color: palette.fg0),
            ),
            second: RepositoryPath(
              repo.path,
              style: typography.meta.copyWith(color: palette.fg2),
            ),
          ),
          branch: switch (glance) {
            null => const SizedBox.shrink(),
            RepoSeen() => _Branch(glance),
            RepoUnreadable() => _Trouble(glance),
          },
          actions: glance is RepoUnreadable &&
                  glance.trouble == RepoTrouble.missing
              ? MissingFolderActions(repo)
              : null,
          counts: glance is RepoSeen
              ? _counts(context, glance)
              : const SizedBox.shrink(),
          fetch: _Fetch(
            glance: glance,
            fetch: fetch,
            focused: focused == RowPart.retry,
            onRetry: onRetry,
          ),
        ),
      ),
    );
  }

  Set<WidgetState> _statesOf(RowPart part) => {
    if (focused == part) WidgetState.focused,
  };

  Widget _counts(BuildContext context, RepoSeen glance) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final said = _saidInstead(glance);
    final quiet = Text(
      said ?? '',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: typography.body.copyWith(color: palette.fg2),
    );
    if (glance.changed == 0 && glance.ahead == 0 && glance.behind == 0) {
      return ExcludeSemantics(child: quiet);
    }
    final strong = typography.bodyStrong.copyWith(
      color: palette.fg0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // Without an upstream there is nothing to count from.
    final showZeros =
        glance.upstream != null &&
        !glance.isUpstreamGone &&
        !glance.isDetached &&
        glance.headSha != null;
    Widget number(int count) => SizedBox(
      width: columns.count,
      child: count == 0 && !showZeros
          ? null
          : ExcludeSemantics(
              child: Text(
                '$count',
                textAlign: TextAlign.right,
                style: count == 0 ? quiet.style : strong,
              ),
            ),
    );
    return Row(
      children: [
        SizedBox(
          width: columns.count,
          child: glance.changed == 0
              ? null
              : Align(
                  alignment: Alignment.centerRight,
                  // Its number stands over those of the other rows.
                  child: Transform.translate(
                    offset: const Offset(_changesPadding, 0),
                    child: AppInteractiveSurface(
                      onTap: onChanges,
                      tooltip: 'Open the changes',
                      semanticLabel:
                          'Open the changes, ${_files(glance.changed)}',
                      visualStates: _statesOf(RowPart.changes),
                      height: AppSpacing.of(context).compactControlHeight,
                      alignment: null,
                      hoverColor: palette.bg4,
                      padding: const EdgeInsets.symmetric(
                        horizontal: _changesPadding - 1,
                      ),
                      child: (context, _) => Center(
                        widthFactor: 1,
                        child: Text('${glance.changed}', style: strong),
                      ),
                    ),
                  ),
                ),
        ),
        if (said != null)
          Expanded(child: ExcludeSemantics(child: quiet))
        else ...[
          number(glance.ahead),
          number(glance.behind),
        ],
      ],
    );
  }

  static const double _changesPadding = 8;

  static String _files(int count) =>
      count == 1 ? '1 file changed' : '$count files changed';

  /// Why there are no commits to push or pull, when that is worth a word.
  static String? _saidInstead(RepoSeen glance) {
    if (glance.operation != InProgressOp.none || glance.isDetached) return null;
    if (glance.headSha == null) return 'No commits yet';
    if (glance.upstream == null) return 'No upstream';
    if (glance.isUpstreamGone) return 'Upstream gone';
    return glance.needsAttention ? null : 'Nothing waiting';
  }

  /// The whole row, for a screen reader.
  String _inWords() {
    final glance = this.glance;
    final fetch = this.fetch;
    return [
      repo.displayName,
      ...switch (glance) {
        null => ['Reading'],
        RepoUnreadable() => [troubleInWords(glance.trouble).what],
        RepoSeen() => [
          _branchInWords(glance),
          ?operationInWords(glance.operation, glance.step),
          if (glance.changed > 0) _files(glance.changed),
          if (glance.ahead > 0) '${commitsInWords(glance.ahead)} to push',
          if (glance.behind > 0) '${commitsInWords(glance.behind)} to pull',
          ?_saidInstead(glance),
        ],
      },
      switch (fetch) {
        null => switch (glance) {
          RepoSeen() => _fetchWords(glance, inWords: true),
          _ => null,
        },
        FetchWaiting() => 'Waiting to fetch',
        FetchRunning() => 'Fetching',
        FetchFailed(:final reason) => 'Not fetched: $reason',
        FetchWithoutRemote() => 'No remote',
      },
    ].nonNulls.join(', ');
  }
}

String _branchInWords(RepoSeen glance) => glance.isDetached
    ? 'Detached at ${glance.headSha?.short() ?? 'an unknown commit'}'
    : glance.branch ?? '';

/// A [RepoTrouble] in plain words, and what it means.
({String what, String why}) troubleInWords(RepoTrouble trouble) =>
    switch (trouble) {
      RepoTrouble.missing => (
        what: 'The folder is gone',
        why: 'Check the drive or location.',
      ),
      RepoTrouble.notARepository => (
        what: 'Not a Git repository',
        why: 'Git finds nothing to read in this folder',
      ),
      RepoTrouble.bare => (
        what: 'A bare repository',
        why: 'It has no working files to show',
      ),
      RepoTrouble.denied => (
        what: 'Access denied',
        why: 'Your user may not read this folder',
      ),
      RepoTrouble.notTrusted => (
        what: 'Git does not trust this folder',
        why: 'It belongs to another user',
      ),
      RepoTrouble.slow => (
        what: 'Git took too long to answer',
        why: 'Refresh to try again',
      ),
      RepoTrouble.other => (
        what: 'Git could not read it',
        why: 'Point here for what Git said',
      ),
    };

class _TwoLines extends StatelessWidget {
  const _TwoLines({required this.first, this.second, this.tooltip});

  final Widget first;
  final Widget? second;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final lines = ExcludeSemantics(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [first, ?second],
      ),
    );
    return tooltip == null
        ? lines
        : Tooltip(message: tooltip, excludeFromSemantics: true, child: lines);
  }
}

class _Branch extends StatelessWidget {
  const _Branch(this.glance);

  final RepoSeen glance;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final operation = operationInWords(glance.operation, glance.step);
    final name = _branchInWords(glance);
    return _TwoLines(
      tooltip: name,
      first: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: glance.isDetached
            ? typography.body.copyWith(color: palette.fg0)
            : typography.sign.copyWith(color: palette.accentCurrent),
      ),
      second: operation == null
          ? null
          : Container(
              padding: const EdgeInsets.fromLTRB(4, 1, 4, 0),
              decoration: BoxDecoration(
                color: palette.warnBg,
                borderRadius: AppRadii.of(context).signRadius,
              ),
              child: Text(
                operation,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: typography.captionStrong.copyWith(
                  color: palette.accentWarn,
                ),
              ),
            ),
    );
  }
}

class _Trouble extends StatelessWidget {
  const _Trouble(this.glance);

  final RepoUnreadable glance;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final (:what, :why) = troubleInWords(glance.trouble);
    return _TwoLines(
      tooltip: glance.detail.isEmpty
          ? '$what\n$why'
          : '$what\n${glance.detail}',
      first: Row(
        children: [
          Icon(
            Icons.error_outline,
            size: AppSpacing.of(context).regularIconSize,
            color: palette.accentErr,
          ),
          SizedBox(width: AppSpacing.of(context).xxs),
          Flexible(
            child: Text(
              what,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: typography.bodyStrong.copyWith(color: palette.fg0),
            ),
          ),
        ],
      ),
      second: Text(
        why,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: typography.meta.copyWith(color: palette.fg2),
      ),
    );
  }
}

/// When it was last fetched, or how its fetch goes.
String _fetchWords(RepoSeen glance, {bool inWords = false}) => switch (glance) {
  RepoSeen(hasRemote: false) => 'No remote',
  RepoSeen(:final lastFetch?) =>
    '${inWords ? 'Last fetch ' : ''}${relativeTime(lastFetch, DateTime.now())}',
  _ => 'Not fetched yet',
};

class _Fetch extends StatelessWidget {
  const _Fetch({
    required this.glance,
    required this.fetch,
    required this.focused,
    required this.onRetry,
  });

  final RepoGlance? glance;
  final RowFetch? fetch;
  final bool focused;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final quiet = typography.body.copyWith(color: palette.fg2);
    Widget words(String text) => ExcludeSemantics(
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: quiet,
      ),
    );
    return switch (fetch) {
      null => switch (glance) {
        null => words('Reading…'),
        final RepoSeen seen => words(_fetchWords(seen)),
        _ => const SizedBox.shrink(),
      },
      FetchWaiting() => words('Waiting'),
      FetchRunning(:final phase, :final fraction) => ExcludeSemantics(
        child: Text(
          [
            if (fraction != null) '${(fraction * 100).round()}%',
            if (phase.isEmpty) 'Fetching' else phase,
          ].join(' '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: quiet.copyWith(
            color: palette.fg0,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      FetchWithoutRemote() => words('No remote'),
      FetchFailed(:final reason, :final detail) => Row(
        children: [
          Flexible(
            child: Tooltip(
              message: detail.isEmpty ? reason : '$reason\n$detail',
              excludeFromSemantics: true,
              child: ExcludeSemantics(
                child: Text(
                  reason,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: typography.bodyStrong.copyWith(
                    color: palette.fg0,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(width: AppSpacing.of(context).xxs),
          AppInteractiveSurface(
            onTap: onRetry,
            semanticLabel: 'Retry the fetch',
            visualStates: {if (focused) WidgetState.focused},
            height: AppSpacing.of(context).compactControlHeight,
            alignment: null,
            hoverColor: palette.bg4,
            foregroundColor: palette.accentCurrent,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: (context, visual) => Center(
              widthFactor: 1,
              child: Text(
                'Retry',
                style: typography.bodyStrong.copyWith(color: visual.foreground),
              ),
            ),
          ),
        ],
      ),
    };
  }
}
