import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// How a line of the sheet stands.
enum LineMark { none, marked, current }

/// Lets the changed lines among some rows be taken with a click. One widget
/// for all of them: the pointer finds its row by its height, and what is taken,
/// chosen or under the pointer is painted over the rows.
class SheetLines extends StatefulWidget {
  const SheetLines({
    required this.pieces,
    required this.lines,
    required this.lineHeight,
    required this.isTaken,
    required this.markOf,
    required this.onTap,
    required this.onMenu,
    required this.child,
    super.key,
  });
  final List<DiffPiece?> pieces;

  /// The changed line of each row, if it has one.
  final List<SheetLine?> lines;
  final double lineHeight;
  final bool Function(SheetLine line) isTaken;
  final LineMark Function(SheetLine line) markOf;
  final ValueChanged<SheetLine> onTap;
  final void Function(SheetLine line, Offset at) onMenu;
  final Widget child;

  @override
  State<SheetLines> createState() => _SheetLinesState();
}

class _SheetLinesState extends State<SheetLines>
    with SingleTickerProviderStateMixin {
  /// Made when a line is first taken or brought back while it is on screen.
  AnimationController? _fade;
  late List<bool> _taken = _takenNow();
  List<double> _before = const [];

  double _level(int i) {
    final end = _taken[i] ? 1.0 : 0.0;
    final fade = _fade;
    if (fade == null || !fade.isAnimating) return end;
    return _before[i] + (end - _before[i]) * fade.value;
  }

  /// The row under the pointer, and where that is on the screen.
  int? _hovered;
  Offset _pointer = Offset.zero;
  ScrollPosition? _scroll;

  List<bool> _takenNow() => [
    for (final line in widget.lines) line != null && widget.isTaken(line),
  ];

  int? _rowAt(Offset local) {
    final row = local.dy ~/ widget.lineHeight;
    return row < 0 || row >= widget.lines.length || widget.lines[row] == null
        ? null
        : row;
  }

  @override
  void didUpdateWidget(SheetLines oldWidget) {
    super.didUpdateWidget(oldWidget);
    final now = _takenNow();
    if (listEquals(now, _taken)) return;
    final motion = AppMotion.of(context);
    if (motion.fast == Duration.zero || _taken.length != now.length) {
      _fade?.value = 1;
      _taken = now;
      _before = const [];
      return;
    }
    _before = List.generate(now.length, _level);
    _taken = now;
    final fade = (_fade ??= AnimationController(vsync: this))..value = 0;
    unawaited(fade.animateTo(1, duration: motion.fast, curve: motion.curve));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if ((_fade?.isAnimating ?? false) &&
        AppMotion.of(context).fast == Duration.zero) {
      _fade?.value = 1;
    }
  }

  @override
  void dispose() {
    _fade?.dispose();
    _scroll?.removeListener(_afterScroll);
    super.dispose();
  }

  void _hover(Offset global) {
    _pointer = global;
    if (_scroll == null) {
      _scroll = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
      _scroll?.addListener(_afterScroll);
    }
    _findRow();
  }

  void _findRow() {
    final box = context.findRenderObject()! as RenderBox;
    final row = _rowAt(box.globalToLocal(_pointer));
    if (row != _hovered) setState(() => _hovered = row);
  }

  /// The wheel moves the lines under a pointer that stays where it is.
  void _afterScroll() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll != null) _findRow();
  });

  void _leave() {
    _scroll?.removeListener(_afterScroll);
    _scroll = null;
    if (_hovered != null) setState(() => _hovered = null);
  }

  void _pick(Offset local, void Function(SheetLine line) act) {
    if (_rowAt(local) case final row?) act(widget.lines[row]!);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return MouseRegion(
      cursor: _hovered == null ? MouseCursor.defer : SystemMouseCursors.click,
      onEnter: (event) => _hover(event.position),
      onHover: (event) => _hover(event.position),
      onExit: (_) => _leave(),
      child: RawGestureDetector(
        excludeFromSemantics: true,
        gestures: {
          _RowTap: GestureRecognizerFactoryWithHandlers<_RowTap>(
            () => _RowTap((at) => _rowAt(at) != null),
            (tap) => tap
              ..onTapUp = (details) {
                _pick(details.localPosition, widget.onTap);
              }
              ..onSecondaryTapDown = (details) {
                _pick(
                  details.localPosition,
                  (line) => widget.onMenu(line, details.globalPosition),
                );
              },
          ),
        },
        child: CustomPaint(
          foregroundPainter: _Marks(
            state: this,
            fade: _fade,
            taken: _taken,
            before: _before,
            marks: [
              for (final (i, line) in widget.lines.indexed)
                switch (line == null ? LineMark.none : widget.markOf(line)) {
                  LineMark.current => palette.interactionFocusRing,
                  _ when i == _hovered => palette.borderStrong,
                  LineMark.marked => palette.accentRemote,
                  LineMark.none => null,
                },
            ],
            paper: palette.bg1,
            direction: Directionality.of(context),
          ),
          child: ExcludeSemantics(
            // The way to a line that is cut stays a button of its own.
            excluding: widget.pieces.every((piece) => piece != null),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Takes a tap on a changed line, and leaves the others to the selection.
class _RowTap extends TapGestureRecognizer {
  _RowTap(this._takes);
  final bool Function(Offset local) _takes;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _takes(event.localPosition) && super.isPointerAllowed(event);
}

class _Marks extends CustomPainter {
  _Marks({
    required this.state,
    required this.fade,
    required this.taken,
    required this.before,
    required this.marks,
    required this.paper,
    required this.direction,
  }) : super(repaint: fade);
  final _SheetLinesState state;
  final AnimationController? fade;
  final List<bool> taken;

  /// What was taken before that, to fade from.
  final List<double> before;
  final List<Color?> marks;
  final Color paper;
  final TextDirection direction;

  /// What is left of a line that is taken.
  static const _pale = 0.28;

  double get _height => state.widget.lineHeight;

  Rect _rowOf(int row, Size size) =>
      Rect.fromLTWH(0, row * _height, size.width, _height);

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < taken.length; i++) {
      final part = state._level(i);
      if (part > 0) {
        // The paper over the line costs less than an opacity.
        canvas.drawRect(
          _rowOf(i, size),
          Paint()..color = paper.withValues(alpha: (1 - _pale) * part),
        );
      }
      if (marks[i] case final color?) {
        canvas.drawRect(
          _rowOf(i, size).deflate(.75),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Marks old) =>
      paper != old.paper ||
      !listEquals(taken, old.taken) ||
      !listEquals(before, old.before) ||
      !listEquals(marks, old.marks);

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (final (i, piece) in state.widget.pieces.indexed)
          if (piece != null)
            CustomPainterSemantics(
              key: ValueKey(i),
              rect: _rowOf(i, size),
              properties: switch (state.widget.lines[i]) {
                null => SemanticsProperties(
                  label: piece.text,
                  textDirection: direction,
                ),
                final line => SemanticsProperties(
                  button: true,
                  selected: taken[i],
                  label: _describe(line.line, isTaken: taken[i]),
                  textDirection: direction,
                  onTap: () => state.widget.onTap(line),
                ),
              },
            ),
      ];

  static String _describe(DiffLine line, {required bool isTaken}) =>
      '${line.kind == DiffLineKind.addition ? 'Added' : 'Removed'} line '
      '${line.content}${isTaken ? ', taken' : ''}';

  @override
  bool shouldRebuildSemantics(_Marks old) => true;
}
