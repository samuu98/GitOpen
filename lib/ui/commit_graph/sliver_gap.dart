import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Room between two parts of a list that grows and shrinks on its own. Its
/// child is laid out at [childHeight] and uncovered from the top, so opening
/// costs no layout of what is inside.
class SliverGap extends SingleChildRenderObjectWidget {
  const SliverGap({
    required this.changes,
    required this.extent,
    super.key,
    this.childHeight = 0,
    this.shift,
    super.child,
  });

  /// Notifies when [extent] or [shift] change.
  final Listenable changes;
  final double Function() extent;
  final double childHeight;

  /// How far the child is drawn from its place.
  final double Function()? shift;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSliverGap(
    changes: changes,
    extent: extent,
    childHeight: childHeight,
    shift: shift,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderSliverGap)
    ..changes = changes
    ..extent = extent
    ..childHeight = childHeight
    ..shift = shift
    ..markNeedsLayout();
}

class _RenderSliverGap extends RenderSliverSingleBoxAdapter {
  _RenderSliverGap({
    required Listenable changes,
    required this.extent,
    required this.childHeight,
    required this.shift,
  }) : _changes = changes;

  Listenable _changes;
  Listenable get changes => _changes;
  set changes(Listenable value) {
    if (value == _changes) return;
    if (attached) {
      _changes.removeListener(markNeedsLayout);
      value.addListener(markNeedsLayout);
    }
    _changes = value;
  }

  double Function() extent;
  double childHeight;
  double Function()? shift;
  final LayerHandle<ClipRectLayer> _clip = LayerHandle<ClipRectLayer>();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _changes.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _changes.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void performLayout() {
    final extent = this.extent();
    child?.layout(
      constraints.asBoxConstraints(
        minExtent: childHeight,
        maxExtent: childHeight,
      ),
    );
    final painted = calculatePaintOffset(constraints, from: 0, to: extent);
    geometry = SliverGeometry(
      scrollExtent: extent,
      paintExtent: painted,
      maxPaintExtent: extent,
      cacheExtent: calculateCacheOffset(constraints, from: 0, to: extent),
      hitTestExtent: painted,
      hasVisualOverflow: child != null,
    );
    if (child case final child?) {
      setChildParentData(child, constraints, geometry!);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final painted = geometry!.paintExtent;
    if (child == null || painted == 0) {
      _clip.layer = null;
      return;
    }
    _clip.layer = context.pushClipRect(
      needsCompositing,
      offset.translate(0, shift?.call() ?? 0),
      Offset.zero & Size(constraints.crossAxisExtent, painted),
      super.paint,
      oldLayer: _clip.layer,
    );
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }
}
