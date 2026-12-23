import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The signs of a commit, then its message, on one line. When they do not fit,
/// the longest signs shorten first, down to [minSignWidth]; the message gives
/// way only after that.
class SignsAndMessage extends MultiChildRenderObjectWidget {
  SignsAndMessage({
    required List<Widget> signs,
    required Widget message,
    required this.gap,
    super.key,
  }) : super(children: [...signs, message]);

  static const double minSignWidth = 56;

  final double gap;

  @override
  RenderSignsAndMessage createRenderObject(BuildContext context) =>
      RenderSignsAndMessage(gap);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSignsAndMessage renderObject,
  ) => renderObject.gap = gap;
}

class _ParentData extends ContainerBoxParentData<RenderBox> {}

class RenderSignsAndMessage extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ParentData> {
  RenderSignsAndMessage(this._gap);

  double _gap;

  /// Signs at their minimum can still be wider than a very narrow row.
  bool _overflows = false;
  final LayerHandle<ClipRectLayer> _clip = LayerHandle<ClipRectLayer>();

  double get gap => _gap;
  set gap(double value) {
    if (value == _gap) return;
    _gap = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ParentData) child.parentData = _ParentData();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    _overflows = false;
    final message = lastChild!;
    final signs = <RenderBox>[];
    for (var c = firstChild!; c != message; c = childAfter(c)!) {
      signs.add(c);
    }
    final loose = BoxConstraints(maxWidth: size.width, maxHeight: size.height);
    final widths = <double>[];
    for (final sign in signs) {
      sign.layout(loose, parentUsesSize: true);
      widths.add(sign.size.width);
    }
    message.layout(loose, parentUsesSize: true);

    final room = math.max(0, size.width - gap * signs.length).toDouble();
    final wanted = widths.fold(message.size.width, (sum, w) => sum + w);
    if (wanted > room && signs.isNotEmpty) {
      final forSigns = room - message.size.width;
      final shrunk = _shorten(widths, forSigns);
      for (final (i, sign) in signs.indexed) {
        if (shrunk[i] < widths[i]) {
          sign.layout(
            loose.copyWith(maxWidth: shrunk[i]),
            parentUsesSize: true,
          );
        }
      }
    }

    var x = 0.0;
    for (final sign in signs) {
      _place(sign, x);
      x += sign.size.width + gap;
    }
    final left = math.max(0, size.width - x).toDouble();
    if (message.size.width > left) {
      message.layout(loose.copyWith(maxWidth: left), parentUsesSize: true);
      _overflows = x > size.width;
    }
    _place(message, x);
  }

  /// Caps the widest signs so that all of them fit in [room], where that is
  /// possible without going under the minimum.
  static List<double> _shorten(List<double> widths, double room) {
    var cap = widths.reduce(math.max);
    var left = room;
    final ascending = [...widths]..sort();
    for (final (i, width) in ascending.indexed) {
      final share = left / (ascending.length - i);
      if (width > share) {
        cap = share;
        break;
      }
      left -= width;
    }
    cap = math.max(cap, SignsAndMessage.minSignWidth);
    return [for (final width in widths) math.min(width, cap)];
  }

  void _place(RenderBox child, double x) {
    (child.parentData! as _ParentData).offset = Offset(
      x,
      (size.height - child.size.height) / 2,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_overflows) {
      _clip.layer = null;
      defaultPaint(context, offset);
      return;
    }
    _clip.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      defaultPaint,
      oldLayer: _clip.layer,
    );
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
