import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Tells the height its child took, after the frame that laid it out.
class MeasuredHeight extends SingleChildRenderObjectWidget {
  const MeasuredHeight({
    required this.onHeight,
    required Widget super.child,
    super.key,
  });
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasuredHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderMeasuredHeight).onHeight = onHeight;
}

class _RenderMeasuredHeight extends RenderProxyBox {
  _RenderMeasuredHeight(this.onHeight);
  ValueChanged<double> onHeight;
  double? _told;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _told) return;
    _told = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(size.height);
    });
  }
}
