import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/ui/common/code_lines.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The lines open for editing, from one up to another of a segment.
typedef _Open = ({int segment, int from, int to, int session});

/// [now], which came after [old], with every line ending that came in as the
/// field has them. A lone CR that was there stays.
TextEditingValue _withFieldEndings(TextEditingValue old, TextEditingValue now) {
  if (!now.text.contains('\r')) return now;
  final (from, to) = _cameIn(old, now);
  if (from == to) return now;
  String fix(int end) =>
      now.text.substring(from, end).replaceAll(RegExp('\r\n?'), '\n');
  final fixed = fix(to);
  int at(int offset) => offset <= from
      ? offset
      : offset < to
      ? from + fix(offset).length
      : offset - (to - from) + fixed.length;
  return TextEditingValue(
    text: now.text.replaceRange(from, to, fixed),
    selection: now.selection.copyWith(
      baseOffset: at(now.selection.baseOffset),
      extentOffset: at(now.selection.extentOffset),
    ),
  );
}

/// The part of [now] that was not in [old]: what took the place of the
/// selection, or else what differs, with line endings whole.
(int, int) _cameIn(TextEditingValue old, TextEditingValue now) {
  final (before, after) = (old.text, now.text);
  if (old.selection.isValid) {
    final from = old.selection.start;
    final to = after.length - (before.length - old.selection.end);
    if (to >= from &&
        after.startsWith(old.selection.textBefore(before)) &&
        after.endsWith(old.selection.textAfter(before))) {
      return (from, to);
    }
  }
  final shorter = math.min(before.length, after.length);
  var from = 0;
  while (from < shorter && before[from] == after[from]) {
    from++;
  }
  var tail = 0;
  while (tail < shorter - from &&
      before[before.length - 1 - tail] == after[after.length - 1 - tail]) {
    tail++;
  }
  var to = after.length - tail;
  if (from == to) return (from, to);
  if (from > 0 && after.startsWith('\r\n', from - 1)) from--;
  if (after.startsWith('\r\n', to - 1)) to++;
  return (from, to);
}

/// The whole file as it will be saved. A click on a line, or
/// [ResultEditorState.edit], opens it for typing with the lines around it: a
/// text field over a large file would lay all of it out at every key.
class ResultEditor extends StatefulWidget {
  const ResultEditor({
    required this.draft,
    required this.onChanged,
    required this.onLongLine,
    super.key,
  });

  final ConflictDraft draft;

  /// Called when an edit makes a segment of [draft] typed, empty, or not empty
  /// any more. The rest of the text is shown only here.
  final VoidCallback onChanged;

  /// Called for a line too long to be edited here.
  final VoidCallback onLongLine;

  @override
  State<ResultEditor> createState() => ResultEditorState();
}

class ResultEditorState extends State<ResultEditor> {
  /// Lines open on each side of the one clicked.
  static const _around = 60;

  late final _vertical = ScrollController(onAttach: _showCurrent);
  final _text = TextEditingController();

  /// What the open field held so far with a CR of the file in it, which an undo
  /// gives back.
  final _withCr = <String>{};
  late final _focus = FocusNode(debugLabel: 'result', onKeyEvent: _onKey);
  late ResultRows _rows = ResultRows(widget.draft);
  late CodeMetrics _metrics;
  double _height = 0;

  /// Under the last line, which the bar would cover.
  static const _scrollbarRoom = 10.0;
  _Open? _open;

  /// The block [_open] is in, as the editor left it.
  ResultBlock? _block;
  int? _shown;

  /// The numbers and grounds under the text field, kept while they are the
  /// same: they are many.
  (Object, Widget)? _under;

  ConflictDraft get _draft => widget.draft;

  @override
  void didUpdateWidget(ResultEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rows = ResultRows(_draft);
    final changed = !identical(oldWidget.draft, _draft);
    if (_open case final open?
        when changed || !identical(_draft.block(open.segment), _block)) {
      _close();
    }
    if (_vertical.hasClients && (changed || _shown != _draft.current)) {
      _showCurrent(_vertical.position);
    }
  }

  @override
  void dispose() {
    _vertical.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _close() {
    _open = null;
    _block = null;
  }

  /// Scrolls to the conflict on screen.
  void _showCurrent(ScrollPosition position) {
    _shown = _draft.current;
    if (_draft.conflicts.isEmpty) return;
    final row = _rows.starts[_draft.conflicts[_draft.current]];
    final end = _rows.count * _metrics.rowHeight + _scrollbarRoom - _height;
    position.correctPixels(
      math.max(0, math.min(math.max(0, row - 3) * _metrics.rowHeight, end)),
    );
  }

  /// Opens the conflict on screen for typing.
  void edit() => _openRow(_rows.starts[_draft.conflicts[_draft.current]]);

  /// Opens the line at [row] with the caret at [column].
  void _openRow(int row, [int column = 0]) {
    if (row < 0 || row >= _rows.count) return;
    final segment = _rows.segmentAt(row);
    _openLine(segment, row - _rows.starts[segment], column);
  }

  void _placeCaret(int offset) {
    _text.selection = TextSelection.collapsed(offset: offset);
    _focus.requestFocus();
  }

  void _belowLastLine() {
    final open = _open;
    if (open != null && _after(open) == _rows.count) {
      _placeCaret(_text.text.length);
    } else {
      _openRow(_rows.count - 1, longDiffLine);
    }
  }

  void _openLine(int segment, int line, int column) {
    final block = _draft.block(segment);
    final lines = block.lines;
    bool isLong(int i) => lines[i].length > longDiffLine;
    if (line < lines.length && isLong(line)) return widget.onLongLine();
    var from = line;
    var to = math.min(line + 1, lines.length);
    while (from > 0 && line - from < _around && !isLong(from - 1)) {
      from--;
    }
    while (to < lines.length && to - line < _around && !isLong(to)) {
      to++;
    }
    final texts = [for (final l in lines.getRange(from, to)) withoutEnding(l)];
    var caret = 0;
    for (final text in texts.take(line - from)) {
      caret += text.length + 1;
    }
    if (texts.isNotEmpty) {
      caret += math.min(column, texts[line - from].length);
    }
    final text = texts.join('\n');
    _withCr.clear();
    if (text.contains('\r')) _withCr.add(text);
    setState(() {
      _open = (
        segment: segment,
        from: from,
        to: to,
        session: (_open?.session ?? 0) + 1,
      );
      _block = block;
      _text.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: caret),
      );
    });
    // After the new field took the node.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  TextEditingValue _format(TextEditingValue old, TextEditingValue now) {
    if (old.text.contains('\r')) _withCr.add(old.text);
    return _withCr.contains(now.text) ? now : _withFieldEndings(old, now);
  }

  void _onTyped(String typed) {
    final open = _open!;
    final old = _draft.block(open.segment).lines.sublist(open.from, open.to);
    final lines = _draft.linesFor(typed, old);
    (bool, bool) look() => (
      _draft.isTyped(open.segment),
      _draft.block(open.segment).lines.isEmpty,
    );
    final before = look();
    setState(() {
      _draft.replace(open.segment, open.from, open.to, lines);
      _block = _draft.block(open.segment);
      _open = (
        segment: open.segment,
        from: open.from,
        to: open.from + lines.length,
        session: open.session,
      );
    });
    if (look() != before) widget.onChanged();
    if (lines.length > 4 * _around) {
      // A large paste: go on around the caret.
      final (line, column) = _caret;
      _openLine(open.segment, open.from + line, column);
    }
  }

  /// Line and column of the caret in the text field.
  (int, int) get _caret {
    final before = _text.selection.textBefore(_text.text);
    final start = before.lastIndexOf('\n') + 1;
    return ('\n'.allMatches(before).length, before.length - start);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final open = _open;
    if (open == null || event is KeyUpEvent || !_text.selection.isValid) {
      return KeyEventResult.ignored;
    }
    final (line, column) = _caret;
    final start = _rows.starts[open.segment];
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        setState(_close);
        node.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp
          when line == 0 && start + open.from > 0 && _plainKey:
        _openRow(start + open.from - 1, column);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown
          when line == '\n'.allMatches(_text.text).length &&
              _after(open) < _rows.count &&
              _plainKey:
        _openRow(_after(open), column);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.backspace
          when _text.selection.isCollapsed &&
              _text.selection.start == 0 &&
              open.from > 0:
        // The line before is not open: join the two here.
        _openLine(open.segment, open.from, 0);
        final now = _text.selection.start;
        if (now == 0) return KeyEventResult.handled;
        _text.value = TextEditingValue(
          text: _text.text.replaceRange(now - 1, now, ''),
          selection: TextSelection.collapsed(offset: now - 1),
        );
        _onTyped(_text.text);
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  static bool get _plainKey {
    final keyboard = HardwareKeyboard.instance;
    return !keyboard.isShiftPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed;
  }

  /// The first row after the open lines.
  int _after(_Open open) => _draft.block(open.segment).lines.isEmpty
      ? _rows.endOf(open.segment)
      : _rows.starts[open.segment] + open.to;

  /// The line at [row], which a click opens where it was clicked.
  Widget _tappable(int row) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapUp: (details) => _openRow(
      row,
      math.max(
        0,
        ((details.localPosition.dx - _metrics.indent) / _metrics.cell).round(),
      ),
    ),
    child: _row(row),
  );

  Widget _row(int row) {
    final segment = _rows.segmentAt(row);
    final line = row - _rows.starts[segment];
    final lines = _draft.block(segment).lines;
    final isConflict = _draft.segments[segment] is ConflictSegment;
    if (line >= lines.length) return _placeholder(segment);
    return CodeRow(
      metrics: _metrics,
      number: _rows.numbers[segment] + line,
      text: withoutEnding(lines[line]),
      added: isConflict,
    );
  }

  /// Stands for a conflict without lines.
  Widget _placeholder(int segment) {
    final palette = AppPalette.of(context);
    final solved = _draft.isSolved(segment);
    final number = _draft.conflicts.indexOf(segment) + 1;
    return Container(
      height: _metrics.rowHeight,
      color: solved ? palette.addedBg : palette.warnBg,
      padding: EdgeInsets.only(left: _metrics.indent),
      alignment: Alignment.centerLeft,
      child: Text(
        solved
            ? 'Conflict $number: no line is kept here'
            : 'Conflict $number: unresolved',
        maxLines: 1,
        softWrap: false,
        style: AppTypography.of(context).meta.copyWith(
          color: solved ? palette.onAdded : palette.accentWarn,
        ),
      ),
    );
  }

  Widget _field(_Open open) {
    final palette = AppPalette.of(context);
    final count = math.max(1, open.to - open.from);
    final number = _rows.numbers[open.segment] + open.from;
    final added = _draft.segments[open.segment] is ConflictSegment;
    final key = (count, number, added, _metrics.rowHeight, palette);
    if (key != _under?.$1) {
      _under = (
        key,
        Column(
          children: [
            for (var i = 0; i < count; i++)
              CodeRow(
                metrics: _metrics,
                number: number + i,
                text: '',
                added: added,
              ),
          ],
        ),
      );
    }
    return SizedBox(
      height: count * _metrics.rowHeight,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) {
                final line = details.localPosition.dy ~/ _metrics.rowHeight;
                var start = 0;
                for (var i = 0; i < line; i++) {
                  start = _text.text.indexOf('\n', start) + 1;
                }
                _placeCaret(start);
              },
              child: _under!.$2,
            ),
          ),
          Positioned.fill(
            left: _metrics.indent,
            child: Semantics(
              label: 'Result, from line $number',
              child: TextField(
                key: ValueKey(open.session),
                controller: _text,
                focusNode: _focus,
                onChanged: _onTyped,
                inputFormatters: [TextInputFormatter.withFunction(_format)],
                maxLines: null,
                style: _metrics.style,
                strutStyle: _metrics.strut,
                cursorColor: palette.accentCurrent,
                scrollPhysics: const NeverScrollableScrollPhysics(),
                decoration: const InputDecoration.collapsed(hintText: ''),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _metrics = CodeMetrics.of(context);
    _rows = ResultRows(_draft);
    final open = _open;
    final before = open == null
        ? _rows.count
        : _rows.starts[open.segment] + open.from;
    final after = open == null ? _rows.count : _after(open);
    Widget rows(int from, int to) => SliverFixedExtentList.builder(
      itemExtent: _metrics.rowHeight,
      itemCount: to - from,
      itemBuilder: (context, i) => _tappable(from + i),
    );
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      child: LayoutBuilder(
        builder: (context, room) {
          _height = math.min(
            room.maxHeight,
            _rows.count * _metrics.rowHeight + _scrollbarRoom,
          );
          return SizedBox(
            height: _height,
            child: CodeScroll(
              vertical: _vertical,
              width: _metrics.widthOf(_rows.cells),
              slivers: [
                rows(0, before),
                SliverToBoxAdapter(child: open == null ? null : _field(open)),
                rows(after, _rows.count),
                SliverToBoxAdapter(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _belowLastLine,
                    child: const SizedBox(height: _scrollbarRoom),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
