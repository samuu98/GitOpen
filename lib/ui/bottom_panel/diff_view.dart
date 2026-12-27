import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/diff/diff_render_budget.dart';
import 'package:gitopen/application/diff/file_summary.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/file_kind_badge.dart';
import 'package:gitopen/ui/common/image_diff_view.dart';
import 'package:gitopen/ui/common/keyboard_scroll.dart';
import 'package:gitopen/ui/common/measured_height.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/common/truncated_diff_banner.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The commit's diff vs its first parent. Leaving the commit stops its git
/// process.
final commitDiffProvider = FutureProvider.family
    .autoDispose<
      DiffResult,
      ({RepoLocation repo, CommitSha sha, bool ignoreWhitespace})
    >(
      (ref, key) async {
        final left = Completer<void>();
        ref.onDispose(left.complete);
        final git = ref.watch(gitReadOperationsProvider);
        return git.getDiff(
          key.repo,
          DiffSpecCommitVsParent(key.sha),
          ignoreWhitespace: key.ignoreWhitespace,
          cancel: left.future,
        );
      },
    );

/// Uncapped single-file diff, fetched when the user asks for the full
/// content of a truncated file.
final _fullFileProvider = FutureProvider.family
    .autoDispose<
      FileDiff?,
      ({
        RepoLocation repo,
        CommitSha sha,
        String path,
        bool ignoreWhitespace,
      })
    >(
      (ref, key) async {
        final git = ref.watch(gitReadOperationsProvider);
        final result = await git.getDiffForFile(
          key.repo,
          DiffSpecCommitVsParent(key.sha),
          key.path,
          ignoreWhitespace: key.ignoreWhitespace,
        );
        return result.files.isEmpty ? null : result.files.first;
      },
      // The person does, from the reason shown.
      retry: (_, _) => null,
    );

/// In place of [TruncatedDiffBanner] when the rest of a file cannot be read.
class _FullDiffFailure extends StatelessWidget {
  const _FullDiffFailure({required this.reason, required this.onRetry});

  final String reason;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: spacing.md,
          vertical: spacing.xxs,
        ),
        color: palette.warnBg,
        child: Row(
          children: [
            Icon(
              Icons.warning_amber,
              size: spacing.regularIconSize,
              color: palette.accentWarn,
            ),
            SizedBox(width: spacing.sm),
            Expanded(
              child: Text(
                'The full diff could not be read. $reason',
                style: AppTypography.of(
                  context,
                ).meta.copyWith(color: palette.accentWarn),
              ),
            ),
            SizedBox(width: spacing.sm),
            AppButton.secondary(
              label: 'Retry',
              icon: Icons.refresh,
              onPressed: onRetry,
              compact: true,
            ),
          ],
        ),
      ),
    );
  }
}

class DiffView extends ConsumerStatefulWidget {
  const DiffView({
    required this.repo,
    required this.sha,
    super.key,
    this.onFileInView,
    this.onHeightChange,
  });
  final RepoLocation repo;
  final CommitSha sha;

  /// Told the path of the file the diff is at, as it scrolls.
  final ValueChanged<String>? onFileInView;

  /// How much taller or shorter the viewport could be to fit the patch.
  final ValueChanged<double>? onHeightChange;

  @override
  ConsumerState<DiffView> createState() => _DiffViewState();
}

class _DiffViewState extends ConsumerState<DiffView> {
  double? _initialOffset;
  late final _scroll = ScrollController(
    onAttach: (position) {
      if (_initialOffset case final offset?) position.correctPixels(offset);
    },
  );
  late final DiffSelection _selection = DiffSelection(_openRows);

  /// The user's own choice per file; other files follow [_expanded].
  final Map<String, bool> _collapsed = {};

  /// Truncated files the user asked the uncapped version of.
  final Set<String> _full = {};

  /// Long lines the user asked to see whole.
  final Set<DiffLine> _inFull = Set.identity();

  /// Heights of what is not made of lines (an image, a notice), once shown.
  final Map<String, double> _tails = {};

  DiffResult? _diff;
  Set<String> _expanded = const {};
  Map<DiffHunk, DiffRows> _rows = Map.identity();
  DiffViewMode? _rowsMode;
  bool? _rowsWordDiff;

  /// The files as drawn last, each with its place in the scroll view.
  List<_FileLayout> _files = const [];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_tellFile);
  }

  /// Says which file is at the top.
  void _tellFile() {
    if (_files.isEmpty ||
        !_scroll.hasClients ||
        ref.read(revealFilePathProvider) != null) {
      return;
    }
    final position = _scroll.position;
    final atEnd =
        position.maxScrollExtent > 0 &&
        position.pixels >= position.maxScrollExtent;
    final line = position.pixels + _revealMargin(position.viewportDimension);
    final file = atEnd
        ? _files.last
        : _files.lastWhere((f) => f.top <= line, orElse: () => _files.first);
    widget.onFileInView?.call(file.file.path);
  }

  /// Around the files.
  static EdgeInsets _padding(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return EdgeInsets.fromLTRB(spacing.sm, spacing.xxs, spacing.sm, spacing.sm);
  }

  /// What is left over a file that is scrolled into view.
  static double _revealMargin(double height) => height * 0.05;

  @override
  void didUpdateWidget(DiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sha == widget.sha && oldWidget.repo == widget.repo) return;
    _collapsed.clear();
    _full.clear();
    _inFull.clear();
    _tails.clear();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _selection.dispose();
    super.dispose();
  }

  bool _isCollapsed(String path) =>
      _collapsed[path] ?? !_expanded.contains(path);

  /// Works out every height from the known height of a line.
  void _layOut(BuildContext context, DiffResult diff, double top) {
    if (!identical(diff, _diff)) {
      _diff = diff;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tellFile();
      });
      // Bound the work of the first frame: a commit touching many files
      // starts with most of them closed.
      _expanded = initiallyExpandedPaths(diff.files);
      _rows = Map.identity();
    }
    final mode = ref.watch(diffViewModeProvider);
    final wordDiff = ref.watch(wordDiffEnabledProvider);
    if (mode != _rowsMode || wordDiff != _rowsWordDiff) {
      _rowsMode = mode;
      _rowsWordDiff = wordDiff;
      _rows = Map.identity();
    }
    final line = DiffMetrics.of(context).lineHeight;
    final header = _FileDiffBlock.headerHeight(context);
    final hunkHeader = _FileDiffBlock.hunkHeaderHeight(context);
    final gap = AppSpacing.of(context).md;
    final files = <_FileLayout>[];
    var at = top;
    for (final file in diff.files) {
      final collapsed = _isCollapsed(file.path);
      final whole = _fullFileProvider((
        repo: widget.repo,
        sha: widget.sha,
        path: file.path,
        ignoreWhitespace: ref.watch(ignoreWhitespaceProvider),
      ));
      final full = _full.contains(file.path) ? ref.watch(whole) : null;
      final shown = full?.value ?? file;
      final summary = fileSummary(shown);
      final visible = collapsed || file.isBinary || summary != null
          ? const <DiffHunk>[]
          : shown.hunks;
      final hunks = <double>[];
      Widget? tail;
      var height = header + 2 + gap;
      if (!collapsed) {
        for (final hunk in visible) {
          final rows = _rows[hunk] ??= DiffRows(
            hunk.lines,
            split: mode == DiffViewMode.sideBySide,
            wordDiff: wordDiff,
            inFull: _inFull,
          );
          hunks.add(
            hunkHeader + rows.rows.length * line + HunkLines.scrollbarRoom,
          );
          height += hunks.last;
        }
        tail = _tail(
          context,
          file,
          full,
          summary: summary,
          truncated: shown.truncated,
          onRetry: () => ref.invalidate(whole),
        );
        if (tail != null) height += _tails[file.path] ?? 40;
      }
      files.add(
        _FileLayout(
          file: file,
          top: at,
          height: height,
          hunks: visible,
          summarized: summary != null,
          hunkHeights: hunks,
          collapsed: collapsed,
          tail: tail,
        ),
      );
      at += height;
    }
    _files = files;
  }

  /// What a file shows besides its lines, if anything.
  Widget? _tail(
    BuildContext context,
    FileDiff file,
    AsyncValue<FileDiff?>? full, {
    required String? summary,
    required bool truncated,
    required VoidCallback onRetry,
  }) {
    if (summary != null || file.isBinary) {
      return summary == null && isImagePath(file.path)
          ? ImageDiffView(
              repo: widget.repo,
              oldPath: file.oldPath ?? file.path,
              newPath: file.path,
              oldRevision: FileRevisionParentOfCommit(widget.sha),
              newRevision: FileRevisionAtCommit(widget.sha),
            )
          : Padding(
              padding: EdgeInsets.all(AppSpacing.of(context).md),
              child: Text(
                summary ?? 'Binary file (no preview)',
                style: TextStyle(
                  color: AppPalette.of(context).fg2,
                  fontStyle: FontStyle.italic,
                ),
              ),
            );
    }
    if (full != null && full.isLoading) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (full != null && full.value == null) {
      return _FullDiffFailure(
        reason: full.hasError
            ? '${full.error}'
            : 'Git gives no changes for this file.',
        onRetry: onRetry,
      );
    }
    return truncated && full == null
        ? TruncatedDiffBanner(
            onLoadFull: () => setState(() => _full.add(file.path)),
          )
        : null;
  }

  Iterable<(DiffRowsKey, List<DiffPiece>)> _openRows() sync* {
    for (final (i, file) in _files.indexed) {
      for (final (j, hunk) in file.hunks.indexed) {
        yield* diffRowGroups(_rows[hunk]!, (i, j));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ignoreWhitespace = ref.watch(ignoreWhitespaceProvider);
    final reveal = ref.watch(revealFilePathProvider);
    final async = ref.watch(
      commitDiffProvider((
        repo: widget.repo,
        sha: widget.sha,
        ignoreWhitespace: ignoreWhitespace,
      )),
    );
    final content = async.when(
      // Keep the current diff visible during background reloads.
      skipLoadingOnReload: true,
      loading: () => null,
      error: (e, _) => AppErrorState(
        message: 'Failed to load changes',
        detail: '$e',
        onRetry: () => ref.invalidate(
          commitDiffProvider((
            repo: widget.repo,
            sha: widget.sha,
            ignoreWhitespace: ignoreWhitespace,
          )),
        ),
      ),
      data: (d) => _content(context, d, reveal),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toolbar(context, content == null ? null : async.value),
        Expanded(
          child: SkeletonHandoff(
            skeleton: const _DiffSkeleton(),
            child: content,
          ),
        ),
      ],
    );
  }

  /// Its place is kept while the diff loads.
  Widget _toolbar(BuildContext context, DiffResult? diff) {
    final collapsed = diff == null
        ? 0
        : diff.files.length - initiallyExpandedPaths(diff.files).length;
    final spacing = AppSpacing.of(context);
    return Visibility(
      visible: diff != null && diff.files.isNotEmpty,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(spacing.md, spacing.xxs, spacing.sm, 0),
        child: Row(
          children: [
            if (collapsed > 0)
              Expanded(
                child: Text(
                  'Large diff — $collapsed of ${diff!.files.length} '
                  'files start collapsed. Click a file to expand it.',
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).meta.copyWith(color: AppPalette.of(context).fg2),
                ),
              )
            else
              const Spacer(),
            const WordDiffToggle(),
            const SizedBox(width: 4),
            const IgnoreWhitespaceToggle(),
            const SizedBox(width: 4),
            const SplitDiffToggle(),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context, DiffResult d, String? reveal) {
    if (reveal != null) _collapsed[reveal] = false;
    final padding = _padding(context);
    _layOut(context, d, padding.top);
    final file = reveal == null
        ? null
        : _files.where((f) => f.file.path == reveal).firstOrNull;
    if (reveal != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ref.read(revealFilePathProvider) != reveal) return;
        if (file != null && _scroll.hasClients) {
          widget.onFileInView?.call(reveal);
        }
        ref.read(revealFilePathProvider.notifier).state = null;
      });
    }
    if (d.files.isEmpty) {
      return const AppEmptyState(
        icon: Icons.difference_outlined,
        title: 'No changes in this commit',
      );
    }
    // Make the diff selectable like normal text. Line-number gutters,
    // the +/- prefix and the hunk/file headers are wrapped in
    // SelectionContainer.disabled (here and in DiffLineRow) so a
    // drag-copy yields only the code content.
    final view = KeyboardScroll(
      controller: _scroll,
      builder: (context, focusNode) => SelectionArea(
        focusNode: focusNode,
        child: SelectionContainer(
          delegate: _selection,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: padding,
            child: WindowedColumn(
              top: padding.top,
              extents: [for (final file in _files) file.height],
              itemBuilder: _file,
            ),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (_, room) {
        _initialOffset = null;
        final end = _files.last.top + _files.last.height + padding.bottom;
        if (widget.onHeightChange != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onHeightChange?.call(end - room.maxHeight);
          });
        }
        if (file != null) {
          // Place even a newly attached list before its visible rows are built.
          final offset = (file.top - _revealMargin(room.maxHeight)).clamp(
            0.0,
            math.max<double>(0, end - room.maxHeight),
          );
          _initialOffset = offset;
          _scroll.positions.singleOrNull?.correctPixels(offset);
        }
        return view;
      },
    );
  }

  Widget _file(BuildContext context, int index) {
    final layout = _files[index];
    final path = layout.file.path;
    return _FileDiffBlock(
      layout: layout,
      rows: _rows,
      selection: _selection,
      index: index,
      onToggle: () => setState(() => _collapsed[path] = !layout.collapsed),
      onShowInFull: (hunk, lines) => setState(() {
        _inFull.addAll(lines);
        _rows.remove(hunk);
      }),
      onTailHeight: (height) {
        if (_tails[path] != height) setState(() => _tails[path] = height);
      },
    );
  }
}

/// One file of the diff as it is drawn.
@immutable
final class _FileLayout {
  const _FileLayout({
    required this.file,
    required this.top,
    required this.height,
    required this.hunks,
    required this.hunkHeights,
    required this.summarized,
    required this.collapsed,
    required this.tail,
  });
  final FileDiff file;

  /// From the start of the scroll view.
  final double top;
  final double height;

  /// The hunks on show, none while collapsed.
  final List<DiffHunk> hunks;
  final List<double> hunkHeights;
  final bool summarized;
  final bool collapsed;
  final Widget? tail;
}

class _FileDiffBlock extends StatelessWidget {
  const _FileDiffBlock({
    required this.layout,
    required this.rows,
    required this.selection,
    required this.index,
    required this.onToggle,
    required this.onShowInFull,
    required this.onTailHeight,
  });
  final _FileLayout layout;
  final Map<DiffHunk, DiffRows> rows;
  final DiffSelection selection;
  final int index;
  final VoidCallback onToggle;
  final void Function(DiffHunk hunk, List<DiffLine> lines) onShowInFull;
  final ValueChanged<double> onTailHeight;

  FileDiff get file => layout.file;

  static double headerHeight(BuildContext context) =>
      13 +
      [
        16.0,
        DiffMetrics.heightOf(context, _pathStyle),
        FileKindBadge.heightOf(context),
      ].reduce(math.max);

  static double hunkHeaderHeight(BuildContext context) =>
      8 + DiffMetrics.heightOf(context, _hunkStyle(context));

  static const _pathStyle = TextStyle(fontSize: 12);

  static TextStyle _hunkStyle(BuildContext context) => AppTypography.of(
    context,
  ).monoSmall.copyWith(fontStyle: FontStyle.italic);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final radii = AppRadii.of(context);
    final headerExtent = headerHeight(context);
    // Below the top border and the header.
    final top = layout.top + 1 + headerExtent;
    final hunkTops = <double>[];
    var at = top;
    for (final height in layout.hunkHeights) {
      hunkTops.add(at);
      at += height;
    }
    final language = languageForPath(file.path);
    return Container(
      margin: EdgeInsets.only(bottom: spacing.md),
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border.all(color: palette.border),
        borderRadius: radii.panelRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(context, headerExtent),
          if (layout.hunks.isNotEmpty)
            WindowedColumn(
              top: top,
              extents: layout.hunkHeights,
              itemBuilder: (context, i) =>
                  _hunk(context, i, hunkTops[i], language),
            ),
          if (layout.tail case final tail?)
            MeasuredHeight(onHeight: onTailHeight, child: tail),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, double height) {
    final palette = AppPalette.of(context);
    final pathLabel = file.oldPath != null && file.oldPath != file.path
        ? '${file.oldPath} → ${file.path}'
        : file.path;
    // The file header is chrome — excluded from text selection. Tapping it
    // collapses/expands the file's diff.
    return SelectionContainer.disabled(
      child: InkWell(
        key: ValueKey('collapse-${file.path}'),
        onTap: onToggle,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            color: palette.bg3,
            border: Border(bottom: BorderSide(color: palette.border)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              Icon(
                layout.collapsed ? Icons.chevron_right : Icons.expand_more,
                size: 16,
                color: palette.fg3,
              ),
              const SizedBox(width: 6),
              FileKindBadge(kind: file.changeKind, compact: true),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  pathLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _pathStyle.copyWith(color: palette.fg0),
                ),
              ),
              if (!layout.summarized)
                Text(
                  '+${file.linesAdded} -${file.linesDeleted}',
                  style: TextStyle(color: palette.fg2, fontSize: 11),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _hunk(BuildContext context, int i, double top, String? language) {
    final palette = AppPalette.of(context);
    final h = layout.hunks[i];
    final headerExtent = hunkHeaderHeight(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: headerExtent,
          color: palette.bg2,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: SelectionContainer.disabled(
            child: Text(
              h.header,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _hunkStyle(context).copyWith(color: palette.fg2),
            ),
          ),
        ),
        HunkLines(
          lines: h.lines,
          roomUnder: HunkLines.scrollbarRoom,
          language: language,
          rows: rows[h],
          place: (
            top: top + headerExtent,
            selection: selection,
            key: (index, i),
          ),
          onShowInFull: (lines) => onShowInFull(h, lines),
        ),
      ],
    );
  }
}

/// A file and its first lines, where the first file of the diff will be.
class _DiffSkeleton extends StatelessWidget {
  const _DiffSkeleton();

  @override
  Widget build(BuildContext context) {
    final line = DiffMetrics.of(context).lineHeight;
    const bar = 10.0;
    return SkeletonList(
      rowHeight: bar,
      gap: line - bar,
      padding:
          _DiffViewState._padding(context) +
          EdgeInsets.only(
            top: (_FileDiffBlock.headerHeight(context) - bar) / 2,
          ),
    );
  }
}
