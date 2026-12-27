import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The signs of a commit, then its message, on one line. A long message
/// leaves the signs 45% of the room. A shorter one allows up to 60%.
class SignsAndMessage extends MultiChildRenderObjectWidget {
  SignsAndMessage({
    required List<Widget> signs,
    required Widget message,
    required this.minWidths,
    required this.gap,
    super.key,
  }) : assert(minWidths.length == signs.length, 'one for each sign'),
       super(children: [...signs, message]);

  /// Including the gaps before the message.
  static const double maxSignShare = .6;

  /// Leaves a few letters of a name readable, at normal text size.
  static const double minSignWidth = 56;

  final List<double> minWidths;
  final double gap;

  @override
  RenderSignsAndMessage createRenderObject(BuildContext context) =>
      RenderSignsAndMessage(gap, minWidths);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSignsAndMessage renderObject,
  ) => renderObject
    ..gap = gap
    ..minWidths = minWidths;
}

class _ParentData extends ContainerBoxParentData<RenderBox> {}

class RenderSignsAndMessage extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ParentData> {
  RenderSignsAndMessage(this._gap, this._minWidths);

  double _gap;
  List<double> _minWidths;

  /// Signs at their minimum can still be wider than a very narrow row.
  bool _overflows = false;
  final LayerHandle<ClipRectLayer> _clip = LayerHandle<ClipRectLayer>();

  double get gap => _gap;
  set gap(double value) {
    if (value == _gap) return;
    _gap = value;
    markNeedsLayout();
  }

  List<double> get minWidths => _minWidths;
  set minWidths(List<double> value) {
    if (listEquals(value, _minWidths)) return;
    _minWidths = value;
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
      sign.layout(BoxConstraints(maxHeight: size.height), parentUsesSize: true);
      widths.add(sign.size.width);
    }
    message.layout(loose, parentUsesSize: true);

    final room = math.max(0, size.width - gap * signs.length).toDouble();
    final limit = size.width * SignsAndMessage.maxSignShare;
    final wanted = widths.fold<double>(0, (sum, w) => sum + w);
    if (wanted + message.size.width > room ||
        wanted + gap * signs.length > limit) {
      final forSigns = math.min(
        math.max<double>(0, limit - gap * signs.length),
        math.max(room * .45, room - message.size.width),
      );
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
  /// possible without going under their minimum.
  List<double> _shorten(List<double> widths, double room) {
    final least = [
      for (final (i, width) in widths.indexed) math.min(width, _minWidths[i]),
    ];
    List<double> at(double cap) => [
      for (final (i, width) in widths.indexed)
        math.max(least[i], math.min(width, cap)),
    ];
    double total(double cap) => at(cap).reduce((sum, width) => sum + width);

    // A higher cap widens the signs one by one: up to the last step that fits,
    // then what is left goes to those that still grow.
    var cap = 0.0;
    for (final step in [...least, ...widths]..sort()) {
      if (total(step) > room) {
        final growing = widths.indexed
            .where((sign) => least[sign.$1] <= cap && sign.$2 > cap)
            .length;
        if (growing > 0) cap += math.max(0, room - total(cap)) / growing;
        break;
      }
      cap = step;
    }
    return at(cap);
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
