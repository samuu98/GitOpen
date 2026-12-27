import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/application/github/review_thread_lines.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/keyboard_scroll.dart';
import 'package:gitopen/ui/common/measured_height.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/github/review_drafts.dart';
import 'package:gitopen/ui/github/review_thread_view.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A request to go to a thread; asking again for the same one is a new object.
final class ThreadReveal {
  ThreadReveal(this.threadId);
  final String threadId;
}

/// The lines picked for a comment: from one to another of a hunk.
typedef _Pick = ({int hunk, int from, int to});

/// Where something stands: under a line of a hunk, or null at the top.
typedef _Place = (int hunk, int line)?;

/// The changes of one file of a pull request with the threads on their lines.
class ReviewDiff extends ConsumerStatefulWidget {
  const ReviewDiff({
    required this.path,
    required this.file,
    required this.threads,
    required this.canComment,
    required this.closed,
    required this.pull,
    required this.token,
    required this.commitSha,
    required this.reveal,
    this.reviewMode,
    this.onReviewMode,
    super.key,
  });

  final String path;

  /// Null when the pull request does not change it any more.
  final PullRequestFile? file;

  /// Those on this file.
  final List<ReviewThread> threads;

  /// Whether the account may open a thread here.
  final bool canComment;
  final CommentsClosed? closed;
  final PullRequestId pull;
  final String token;
  final String commitSha;
  final ThreadReveal? reveal;
  final DiffViewMode? reviewMode;
  final ValueChanged<DiffViewMode>? onReviewMode;

  @override
  ConsumerState<ReviewDiff> createState() => _ReviewDiffState();
}

class _ReviewDiffState extends ConsumerState<ReviewDiff> {
  /// A guess at what is not measured yet.
  static const double _unmeasured = 140;

  final ScrollController _scroll = ScrollController();
  late final DiffSelection _selection = DiffSelection(_allRows);
  final Map<String, FocusNode> _nodes = {};

  /// Of the threads and drafts, to find those built.
  final Map<String, GlobalKey> _keys = {};
  final Set<DiffLine> _inFull = Set.identity();

  /// Heights of the threads and drafts, by place.
  final Map<_Place, double> _heights = {};

  late List<DiffHunk> _hunks = _parse();
  Map<DiffHunk, DiffRows> _rows = Map.identity();
  (DiffViewMode, bool)? _rowsFor;

  /// From the start of the scroll view.
  List<double> _hunkTops = const [];
  double _hunkHeader = 0;
  Map<DiffLine, LineSlot> _under = Map.identity();

  FocusNode? _diffNode;
  _Pick? _pick;

  /// Where a Shift+click goes on from.
  _Pick? _lastPick;

  /// The mouse is taking lines.
  bool _isDragging = false;

  /// The line last under it.
  DiffLine? _hovered;

  /// The threads and drafts by place, as they were laid out last.
  Map<_Place, List<String>> _placed = const {};

  List<DiffHunk> _parse() => parseGitHubPatch(widget.file?.patch ?? '');

  @override
  void initState() {
    super.initState();
    if (widget.reveal case final reveal?) _reveal(reveal);
  }

  @override
  void didUpdateWidget(ReviewDiff oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file?.patch != widget.file?.patch) {
      _hunks = _parse();
      _rows = Map.identity();
      _inFull.clear();
      _hovered = null;
      _heights.clear();
      _pick = _lastPick = null;
    }
    final reveal = widget.reveal;
    if (reveal != null && !identical(reveal, oldWidget.reveal)) _reveal(reveal);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _selection.dispose();
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _nodeOf(String id) => _nodes[id] ??= FocusNode(debugLabel: id);

  GlobalKey _keyOf(String id) => _keys[id] ??= GlobalKey(debugLabel: id);

  ReviewDrafts get _drafts =>
      ref.read(reviewDraftsProvider(widget.pull).notifier);

  Iterable<(DiffRowsKey, List<DiffPiece>)> _allRows() sync* {
    for (final (i, hunk) in _hunks.indexed) {
      if (_rows[hunk] case final rows?) yield* diffRowGroups(rows, (0, i));
    }
  }

  // --- Going to a place -----------------------------------------------------

  /// Scrolls to the thread, and gives it the focus once it is built.
  void _reveal(ThreadReveal reveal) => _goTo(reveal.threadId);

  void _goTo(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final place = _placed.entries
          .where((entry) => entry.value.contains(id))
          .firstOrNull;
      if (place == null) return;
      if (_keyOf(id).currentContext != null) return _show(id);
      final position = _scroll.position;
      final top = place.key == null ? 0.0 : _bottomOf(place.key!);
      // Some of the lines it is about stay in sight over it.
      position.jumpTo(
        (top - position.viewportDimension * 0.25).clamp(
          0.0,
          math.max(position.maxScrollExtent, top),
        ),
      );
      WidgetsBinding.instance
        ..scheduleFrame()
        ..addPostFrameCallback((_) => _show(id));
    });
  }

  void _show(String id) {
    if (!mounted || _keyOf(id).currentContext == null) return;
    _nodeOf(id).requestFocus();
    _bringInSight(id);
  }

  /// Scrolls no more than it takes to show [id], from its start when it is
  /// taller than the view, or its [end].
  void _bringInSight(String id, {bool end = false}) {
    final box = mounted ? _keyOf(id).currentContext?.findRenderObject() : null;
    if (box is! RenderBox) return;
    // Not by [ScrollPosition.ensureVisible]: it would measure in the sideways
    // scroll view of the lines.
    final position = _scroll.position;
    final view = position.context.notificationContext!.findRenderObject();
    final top = box.localToGlobal(Offset.zero, ancestor: view).dy;
    final below = math.max(
      0,
      top + box.size.height - position.viewportDimension,
    );
    final by = end ? below : math.min(top, below);
    if (by == 0) return;
    position.jumpTo(
      (position.pixels + by).clamp(0.0, position.maxScrollExtent),
    );
  }

  /// What is being written stays in sight, with its buttons and its errors.
  void _followWriting(_Place place) {
    final drafts = ref.read(reviewDraftsProvider(widget.pull)).drafts;
    for (final id in _placed[place] ?? const <String>[]) {
      if (_nodeOf(id).hasFocus &&
          (drafts.containsKey(id) ||
              drafts.containsKey(ReviewDraft.replyId(id)))) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _bringInSight(id, end: true),
        );
      }
    }
  }

  /// Where the line at [place] ends, from the start of the scroll view.
  double _bottomOf((int, int) place) {
    final (h, line) = place;
    final hunk = _hunks[h];
    final height = DiffMetrics.of(context).lineHeight;
    var at = _hunkTops[h] + _hunkHeader;
    for (final row in _rows[hunk]!.rows) {
      at += height;
      if (identical(row.left?.line, hunk.lines[line]) ||
          identical(row.right?.line, hunk.lines[line])) {
        break;
      }
      for (final slot in HunkLines.slotsUnder(row, _under)) {
        at += slot.height;
      }
    }
    return at;
  }

  /// A place took another height: what is in sight stays where it is.
  void _measured(_Place place, double height) {
    final known = _heights[place] ?? _unmeasured;
    if (_heights[place] == height) return;
    final isAbove =
        _scroll.hasClients &&
        _scroll.offset > 0 &&
        (place == null ? 0 : _bottomOf(place)) + known <= _scroll.offset;
    setState(() => _heights[place] = height);
    _followWriting(place);
    if (isAbove) {
      _scroll.jumpTo(math.max(0, _scroll.offset + height - known));
    }
  }

  // --- Picking lines --------------------------------------------------------

  void _startPicking() {
    if (_hunks.isEmpty) return;
    _diffNode?.requestFocus();
    final (h, line) = _firstInSight();
    setState(() => _pick = (hunk: h, from: line, to: line));
  }

  (int, int) _firstInSight() {
    if (!_scroll.hasClients || _scroll.offset == 0) return (0, 0);
    for (final (h, hunk) in _hunks.indexed) {
      for (var line = 0; line < hunk.lines.length; line++) {
        if (_bottomOf((h, line)) - DiffMetrics.of(context).lineHeight >=
            _scroll.offset) {
          return (h, line);
        }
      }
    }
    return (_hunks.length - 1, _hunks.last.lines.length - 1);
  }

  /// Moves the picked line by [step], or takes the lines up to there.
  void _step(int step, {required bool extend}) {
    final (:hunk, :from, :to) = _pick!;
    var h = hunk;
    var line = to + step;
    if (extend) {
      // A comment is about lines of one hunk.
      line = line.clamp(0, _hunks[h].lines.length - 1);
    } else if (line < 0) {
      if (h == 0) return;
      h--;
      line = _hunks[h].lines.length - 1;
    } else if (line >= _hunks[h].lines.length) {
      if (h == _hunks.length - 1) return;
      h++;
      line = 0;
    }
    setState(() => _pick = (hunk: h, from: extend ? from : line, to: line));
    final position = _scroll.position;
    final bottom = _bottomOf((h, line));
    final height = DiffMetrics.of(context).lineHeight;
    final up = math.max(0, bottom - 2 * height).toDouble();
    final down = bottom + height - position.viewportDimension;
    if (position.pixels > up) {
      position.jumpTo(up);
    } else if (position.pixels < down) {
      position.jumpTo(math.min(down, position.maxScrollExtent));
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !(_diffNode?.hasPrimaryFocus ?? false)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (_pick == null) {
      if (key != LogicalKeyboardKey.enter || !widget.canComment) {
        return KeyEventResult.ignored;
      }
      _startPicking();
      return KeyEventResult.handled;
    }
    final shift = HardwareKeyboard.instance.isShiftPressed;
    switch (key) {
      case LogicalKeyboardKey.arrowDown:
        _step(1, extend: shift);
      case LogicalKeyboardKey.arrowUp:
        _step(-1, extend: shift);
      case LogicalKeyboardKey.enter:
        _write();
      case LogicalKeyboardKey.escape:
        setState(() => _pick = null);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Opens a new comment on the picked lines.
  void _write() {
    final pick = _pick;
    if (pick == null) return;
    final anchor = anchorOf(_hunks[pick.hunk].lines, pick.from, pick.to);
    _open(ReviewDraft.onLines(widget.path, anchor, _hunks));
  }

  void _open(ReviewDraft draft) {
    _drafts.open(draft);
    setState(() {
      _lastPick = _pick;
      _pick = null;
    });
    _goTo(draft.id);
  }

  /// The "+" and the picked ground of a line.
  Widget _wrapLine(DiffLine line, Widget child, {required bool old}) {
    // Side by side, an unchanged line is commented on the right.
    final isLeft = line.kind == DiffLineKind.deletion;
    final split = _rowsFor!.$1 == DiffViewMode.sideBySide;
    final takes = !split || old == isLeft;
    return _PickableLine(
      label: 'Comment on ${describeAnchor(_anchorAt(line))}',
      isPicked: _isPicked(line),
      isEnabled: takes,
      onDown: () => _take(line, extend: false),
      onExtend: () => _take(line, extend: true),
      onEnter: () {
        _hovered = line;
        if (_isDragging) _take(line, extend: true);
      },
      onDragStart: () {
        _isDragging = true;
        _take(line, extend: false);
        // The pointer may be on another line before this counts as a drag.
        if (_hovered case final now?) _take(now, extend: true);
      },
      onEnd: _write,
      child: child,
    );
  }

  void _endDrag({required bool write}) {
    if (!_isDragging) return;
    _isDragging = false;
    if (write) {
      _write();
    } else {
      setState(() => _pick = null);
    }
  }

  static DiffAnchor _anchorAt(DiffLine line) {
    final side = commentSideOf(line);
    return DiffAnchor(line: lineNumberOn(side, line)!, side: side);
  }

  (int, int)? _find(DiffLine line) {
    for (final (h, hunk) in _hunks.indexed) {
      final at = hunk.lines.indexWhere((l) => identical(l, line));
      if (at >= 0) return (h, at);
    }
    return null;
  }

  bool _isPicked(DiffLine line) {
    final pick = _pick;
    if (pick == null) return false;
    final lines = _hunks[pick.hunk].lines;
    final first = math.min(pick.from, pick.to);
    final last = math.max(pick.from, pick.to);
    for (var i = first; i <= last; i++) {
      if (identical(lines[i], line)) return true;
    }
    return false;
  }

  void _take(DiffLine line, {required bool extend}) {
    final (h, at) = _find(line)!;
    final pick = _pick ?? _lastPick;
    setState(
      () => _pick = extend && pick != null && pick.hunk == h
          ? (hunk: h, from: pick.from, to: at)
          : (hunk: h, from: at, to: at),
    );
  }

  // --- Layout ---------------------------------------------------------------

  /// Gives every thread and draft its place, and works out every height.
  void _layOut(
    BuildContext context,
    Map<String, ReviewDraft> drafts,
    DiffViewMode mode, {
    required bool wordDiff,
  }) {
    if (_rowsFor != (mode, wordDiff)) {
      _rowsFor = (mode, wordDiff);
      _rows = Map.identity();
    }
    final split = mode == DiffViewMode.sideBySide;

    final placement = placeThreads(_hunks, widget.threads);
    final content = <_Place, List<(String, bool, Widget)>>{};
    void place(_Place at, String id, Widget child, {required bool old}) =>
        (content[at] ??= []).add((id, old, child));

    void placeThread(_Place at, ReviewThread thread) => place(
      at,
      thread.id,
      ReviewThreadView(
        key: _keyOf(thread.id),
        thread: thread,
        pull: widget.pull,
        token: widget.token,
        commitSha: widget.commitSha,
        closed: widget.closed,
        focusNode: _nodeOf(thread.id),
        isOffTheDiff: at == null,
      ),
      old: thread.anchor?.side == 'LEFT',
    );
    for (final thread in placement.atTop) {
      placeThread(null, thread);
    }
    for (final MapEntry(:key, :value) in placement.underLines.entries) {
      for (final thread in value) {
        placeThread(key, thread);
      }
    }
    for (final draft in drafts.values) {
      if (draft.threadId != null || draft.path != widget.path) continue;
      final anchor = draft.anchor == null
          ? null
          : followAnchor(_hunks, draft.anchor!, draft.diff);
      final found = anchor == null ? null : findAnchor(_hunks, anchor);
      place(
        found == null ? null : (found.$1, found.$3),
        draft.id,
        ReviewDraftView(
          key: _keyOf(draft.id),
          draft: draft,
          pull: widget.pull,
          token: widget.token,
          commitSha: widget.commitSha,
          anchor: anchor,
          closed: widget.closed,
          focusNode: _nodeOf(draft.id),
          onLeave: () => _diffNode?.requestFocus(),
        ),
        old: anchor?.side == 'LEFT',
      );
    }
    _placed = {
      for (final MapEntry(:key, :value) in content.entries)
        key: [for (final (id, _, _) in value) id],
    };
    _heights.removeWhere((place, _) => !content.containsKey(place));

    Widget column(_Place at) => MeasuredHeight(
      key: ValueKey(at),
      onHeight: (height) => _measured(at, height),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (_, old, child) in content[at]!)
            if (split && at != null)
              _OnItsSide(old: old, child: child)
            else
              child,
        ],
      ),
    );

    _under = Map.identity();
    for (final at in content.keys) {
      if (at == null) continue;
      _under[_hunks[at.$1].lines[at.$2]] = (
        height: _heights[at] ?? _unmeasured,
        child: column(at),
      );
    }
    _atTop = content.containsKey(null) ? column(null) : null;
    _hunkHeader = _hunkHeaderHeight(context);
    final line = DiffMetrics.of(context).lineHeight;
    var top = _atTop == null ? 0.0 : _heights[null] ?? _unmeasured;
    final tops = <double>[];
    for (final hunk in _hunks) {
      tops.add(top);
      final rows = _rows[hunk] ??= DiffRows(
        hunk.lines,
        split: split,
        wordDiff: wordDiff,
        inFull: _inFull,
      );
      top += _hunkHeader + rows.rows.length * line;
      for (final under in hunk.lines) {
        top += _under[under]?.height ?? 0;
      }
    }
    _hunkTops = [...tops, top];
  }

  Widget? _atTop;

  static TextStyle _hunkStyle(BuildContext context) =>
      AppTypography.of(context).monoSmall;

  static double _hunkHeaderHeight(BuildContext context) =>
      8 + DiffMetrics.heightOf(context, _hunkStyle(context));

  @override
  Widget build(BuildContext context) {
    final drafts = ref.watch(
      reviewDraftsProvider(widget.pull).select((s) => s.drafts),
    );
    final mode = ref.watch(diffViewModeProvider);
    final wordDiff = ref.watch(wordDiffEnabledProvider);
    return LayoutBuilder(
      builder: (context, room) {
        // A split cell also has a 40 px gutter and 21 px of padding and rule.
        final narrow =
            widget.onReviewMode != null &&
            room.maxWidth < 2 * (61 + 45 * DiffMetrics.of(context).cell) + 1;
        _layOut(
          context,
          drafts,
          widget.reviewMode ?? (narrow ? DiffViewMode.unified : mode),
          wordDiff: wordDiff,
        );
        return _view(context);
      },
    );
  }

  Widget _view(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context),
        Expanded(
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: widget.canComment && _hunks.isNotEmpty
                ? 'Changes of ${widget.path}. '
                      'Enter picks lines to comment on.'
                : 'Changes of ${widget.path}',
            child: KeyboardScroll(
              controller: _scroll,
              builder: (context, node) {
                _diffNode = node;
                return Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: _onKey,
                  child: SelectionArea(
                    focusNode: node,
                    child: SelectionContainer(
                      delegate: _selection,
                      // Not on the lines: the one a drag began on may be out
                      // of sight, and not built any more, when it ends.
                      child: Listener(
                        onPointerUp: (_) => _endDrag(write: true),
                        onPointerCancel: (_) => _endDrag(write: false),
                        child: SingleChildScrollView(
                          controller: _scroll,
                          child: _lines(context),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (_pick case final pick?) _pickBar(context, pick),
      ],
    );
  }

  Widget _lines(BuildContext context) {
    final palette = AppPalette.of(context);
    final language = languageForPath(widget.path);
    final note = _hunks.isNotEmpty
        ? null
        : widget.file == null
        ? 'The pull request does not change this file any more.'
        : 'GitHub does not send the changes of this file: it is binary, '
              'renamed only, or too large. Open the pull request on GitHub to '
              'see it.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_atTop case final atTop?) SelectionContainer.disabled(child: atTop),
        if (note != null)
          Padding(
            padding: AppSpacing.of(context).panel,
            child: Text(
              note,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg2),
            ),
          ),
        if (_hunks.isNotEmpty)
          WindowedColumn(
            top: _hunkTops.first,
            extents: [
              for (var i = 0; i < _hunks.length; i++)
                _hunkTops[i + 1] - _hunkTops[i],
            ],
            itemBuilder: (context, i) {
              final hunk = _hunks[i];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    height: _hunkHeader,
                    color: palette.bg2,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: SelectionContainer.disabled(
                      child: Text(
                        hunk.header,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _hunkStyle(context).copyWith(color: palette.fg2),
                      ),
                    ),
                  ),
                  HunkLines(
                    lines: hunk.lines,
                    language: language,
                    rows: _rows[hunk],
                    place: (
                      top: _hunkTops[i] + _hunkHeader,
                      selection: _selection,
                      key: (0, i),
                    ),
                    onShowInFull: (lines) => setState(() {
                      _inFull.addAll(lines);
                      _rows.remove(hunk);
                    }),
                    under: _under,
                    wrapLine: widget.canComment ? _wrapLine : null,
                  ),
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _header(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final file = widget.file;
    return Container(
      constraints: BoxConstraints(minHeight: spacing.regularControlHeight),
      padding: EdgeInsets.symmetric(horizontal: spacing.md),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Tooltip(
              message: widget.path,
              child: Text(
                widget.path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: typography.bodyStrong.copyWith(color: palette.fg0),
              ),
            ),
          ),
          if (file != null) ...[
            SizedBox(width: spacing.sm),
            LineCounts(additions: file.additions, deletions: file.deletions),
          ],
          SizedBox(width: spacing.sm),
          if (widget.canComment) ...[
            if (_hunks.isNotEmpty)
              AppIconButton(
                icon: Icons.add_comment_outlined,
                tooltip: 'Pick lines to comment on',
                selected: _pick != null,
                onPressed: _startPicking,
              ),
            if (file != null)
              AppIconButton(
                icon: Icons.note_add_outlined,
                tooltip: 'Comment on the whole file',
                onPressed: () => _open(ReviewDraft.onFile(widget.path)),
              ),
          ],
          const WordDiffToggle(),
          SplitDiffToggle(
            mode: _rowsFor!.$1,
            onChanged: widget.onReviewMode,
          ),
        ],
      ),
    );
  }

  /// Under the diff, so no line moves while they are picked.
  Widget _pickBar(BuildContext context, _Pick pick) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final lines = _hunks[pick.hunk].lines;
    final about = describeAnchor(anchorOf(lines, pick.from, pick.to));
    return Semantics(
      liveRegion: true,
      container: true,
      label: '$about: ${lines[pick.to].content.trim()}',
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: spacing.md,
          vertical: spacing.xs,
        ),
        decoration: BoxDecoration(
          color: palette.bg2,
          border: Border(top: BorderSide(color: palette.border)),
        ),
        child: ExcludeSemantics(
          child: Text(
            '${about[0].toUpperCase()}${about.substring(1)}. '
            'Arrows move, Shift takes more lines, Enter writes, Esc leaves.',
            style: AppTypography.of(context).meta.copyWith(color: palette.fg2),
          ),
        ),
      ),
    );
  }
}

/// Lines added and taken away, each with its sign.
class LineCounts extends StatelessWidget {
  const LineCounts({
    required this.additions,
    required this.deletions,
    super.key,
  });

  final int additions;
  final int deletions;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).meta.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Semantics(
      label: '$additions added, $deletions removed',
      excludeSemantics: true,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '+$additions',
              style: TextStyle(color: palette.onAdded),
            ),
            const TextSpan(text: '  '),
            TextSpan(
              text: '−$deletions',
              style: TextStyle(color: palette.accentErr),
            ),
          ],
        ),
        style: style,
      ),
    );
  }
}

/// In the side-by-side view, over the side its line is in.
class _OnItsSide extends StatelessWidget {
  const _OnItsSide({required this.old, required this.child});

  final bool old;
  final Widget child;

  /// Less than this, and it takes the room it needs from the other half.
  static const double _minWidth = 380;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final sides = SplitSides.maybeOf(context);
      final left = sides == null || sides.all > width
          ? width / 2
          : width * sides.old / sides.all;
      return Align(
        alignment: old ? Alignment.topLeft : Alignment.topRight,
        heightFactor: 1,
        child: SizedBox(
          width: math.min(
            width,
            math.max(_minWidth, old ? left : width - left),
          ),
          child: child,
        ),
      );
    },
  );
}

/// A line of the diff that takes a comment: from the "+" that shows under the
/// pointer, or by drawing over the numbers.
class _PickableLine extends StatefulWidget {
  const _PickableLine({
    required this.label,
    required this.isPicked,
    required this.isEnabled,
    required this.onDown,
    required this.onExtend,
    required this.onEnter,
    required this.onDragStart,
    required this.onEnd,
    required this.child,
  });

  final String label;
  final bool isPicked;
  final bool isEnabled;
  final VoidCallback onDown;
  final VoidCallback onExtend;
  final VoidCallback onEnter;
  final VoidCallback onDragStart;
  final VoidCallback onEnd;
  final Widget child;

  @override
  State<_PickableLine> createState() => _PickableLineState();
}

class _PickableLineState extends State<_PickableLine> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (widget.isEnabled) setState(() => _isHovered = true);
        widget.onEnter();
      },
      onExit: (_) => setState(() => _isHovered = false),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (widget.isPicked)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.accentCurrent.withValues(alpha: 0.18),
                  ),
                ),
              ),
            ),
          if (widget.isEnabled)
            Positioned(
              // The ground of a picked line comes and goes before it, and a
              // drag under way must not start over.
              key: const ValueKey('numbers'),
              left: 0,
              top: 0,
              bottom: 0,
              width: 46,
              child: ExcludeSemantics(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HardwareKeyboard.instance.isShiftPressed
                          ? widget.onExtend()
                          : widget.onDown();
                      widget.onEnd();
                    },
                    onPanStart: (_) => widget.onDragStart(),
                    child: _isHovered
                        ? Align(
                            alignment: Alignment.centerLeft,
                            child: Tooltip(
                              message: widget.label,
                              child: Container(
                                margin: const EdgeInsets.only(left: 2),
                                decoration: BoxDecoration(
                                  color: palette.accentCurrent,
                                  borderRadius: AppRadii.of(context).signRadius,
                                ),
                                child: Icon(
                                  Icons.add,
                                  size: AppSpacing.of(context).regularIconSize,
                                  color: palette.onAccentCurrent,
                                ),
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
