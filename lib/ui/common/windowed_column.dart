import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// A column of children of known height inside a vertical scroll view. It
/// builds those near the viewport and leaves room for the others, so a jump
/// needs no target that is already built.
///
/// Unlike a lazy list it keeps every built child in its place, also while part
/// of it is selected, which text selection relies on.
class WindowedColumn extends StatefulWidget {
  const WindowedColumn({
    required this.extents,
    required this.itemBuilder,
    super.key,
    this.top,
    this.selectionOf,
    this.versionOf,
  });

  /// Height of each child.
  final List<double> extents;
  final Widget Function(BuildContext context, int index) itemBuilder;

  /// Where the column starts in the scroll view, or null to build everything.
  final double? top;

  /// Gives the selection of one child, when it is not a plain one.
  final StaticSelectionContainerDelegate Function(int index)? selectionOf;

  /// Everything one child is drawn from. While it stays equal the child is not
  /// built again; without it, every child is whenever this widget changes.
  final Object Function(int index)? versionOf;

  @override
  State<WindowedColumn> createState() => _WindowedColumnState();
}

class _WindowedColumnState extends State<WindowedColumn> {
  /// Built beyond each edge of the viewport.
  static const _margin = 150.0;

  ScrollPosition? _position;
  late List<double> _offsets = _sum();
  (int, int) _window = (0, 0);

  /// Children that hold part of the selection.
  final Set<int> _selected = {};

  /// The children as built since this widget last changed: a scroll builds only
  /// the ones that come into the window.
  final Map<int, Widget> _children = {};
  final Map<int, Object?> _versions = {};

  List<double> _sum() {
    var at = 0.0;
    return [0, for (final extent in widget.extents) at += extent];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = widget.top == null
        ? null
        : Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (position != _position) {
      _position?.removeListener(_follow);
      _position = position?..addListener(_follow);
    }
    _children.clear();
    _window = _inView();
  }

  @override
  void didUpdateWidget(WindowedColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.extents, widget.extents)) _offsets = _sum();
    final versionOf = widget.versionOf;
    _children.removeWhere(
      (i, _) =>
          versionOf == null ||
          i >= widget.extents.length ||
          versionOf(i) != _versions[i],
    );
    _window = _inView();
  }

  @override
  void dispose() {
    _position?.removeListener(_follow);
    super.dispose();
  }

  void _follow() {
    if (!mounted || _inView() == _window) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _follow());
      return;
    }
    setState(() => _window = _inView());
  }

  /// First child in the window and the one after the last; the same when all of
  /// them are out of it.
  (int, int) _inView() {
    final count = widget.extents.length;
    final position = _position;
    if (position == null) return (0, count);
    final start = position.pixels - widget.top!;
    final height = position.hasViewportDimension
        ? position.viewportDimension
        : MediaQuery.sizeOf(context).height;
    final first = _childAt(start - _margin);
    if (start + height + _margin < 0 || start - _margin > _offsets.last) {
      return (first, first);
    }
    return (first, math.min(count, _childAt(start + height + _margin) + 1));
  }

  /// The child at [offset], or the nearest.
  int _childAt(double offset) {
    var low = 0;
    var high = math.max(0, widget.extents.length - 1);
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_offsets[middle + 1] > offset) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return low;
  }

  @override
  Widget build(BuildContext context) {
    final (first, end) = _window;
    final count = widget.extents.length;
    final built = [
      for (final i in _selected)
        if (i < count && (i < first || i >= end)) i,
      for (var i = first; i < end; i++) i,
    ]..sort();
    final children = <Widget>[];
    var at = 0.0;
    void leaveRoom(double until, Key key) {
      if (until > at) children.add(SizedBox(key: key, height: until - at));
    }

    _children.removeWhere((i, _) => !built.contains(i));
    for (final i in built) {
      leaveRoom(_offsets[i], ValueKey((i, 'room')));
      if (!_children.containsKey(i)) {
        _versions[i] = widget.versionOf?.call(i);
      }
      children.add(
        _children[i] ??= _Selection(
          key: ValueKey(i),
          delegate: () =>
              widget.selectionOf?.call(i) ?? StaticSelectionContainerDelegate(),
          onChanged: ({required selected}) =>
              selected ? _selected.add(i) : _selected.remove(i),
          child: widget.itemBuilder(context, i),
        ),
      );
      at = _offsets[i + 1];
    }
    leaveRoom(_offsets[count], const ValueKey('room'));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// Reports whether [child] holds part of the selection.
class _Selection extends StatefulWidget {
  const _Selection({
    required this.delegate,
    required this.onChanged,
    required this.child,
    super.key,
  });
  final StaticSelectionContainerDelegate Function() delegate;
  final void Function({required bool selected}) onChanged;
  final Widget child;

  @override
  State<_Selection> createState() => _SelectionState();
}

class _SelectionState extends State<_Selection> {
  StaticSelectionContainerDelegate? _delegate;

  void _report() => widget.onChanged(selected: _delegate!.value.hasSelection);

  @override
  void dispose() {
    _delegate
      ?..removeListener(_report)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (SelectionContainer.maybeOf(context) == null) return widget.child;
    return SelectionContainer(
      delegate: _delegate ??= widget.delegate()..addListener(_report),
      child: widget.child,
    );
  }
}
