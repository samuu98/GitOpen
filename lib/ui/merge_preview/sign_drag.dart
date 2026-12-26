import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A place of the graph that is dragged or dropped on.
final class DragPlace {
  const DragPlace({
    required this.end,
    required this.sha,
    this.isCurrent = false,
    this.isTag = false,
  });

  final PreviewEnd end;
  final CommitSha sha;
  final bool isCurrent;
  final bool isTag;
}

/// What [dragged] would do on [on]: the first action that can join the two,
/// or why none can.
({PreviewAction? action, String? why}) dropOn(DragPlace dragged, DragPlace on) {
  final name = on.end.name;
  if (on.isTag) return (action: null, why: '$name is a tag: it never moves.');
  if (dragged.end.isCommit) {
    return on.isCurrent
        ? (action: PreviewAction.cherryPick, why: null)
        : (
            action: null,
            why: 'A copy goes onto the current branch: check out $name first.',
          );
  }
  if (dragged.sha == on.sha) {
    return (action: null, why: '$name is on the same commit.');
  }
  for (final action in const [PreviewAction.merge, PreviewAction.rebase]) {
    if (whyNever(action, dragged.end, on.end) == null) {
      return (action: action, why: null);
    }
  }
  return (
    action: null,
    why: whyNever(PreviewAction.merge, dragged.end, on.end),
  );
}

/// Lets the signs and the stops inside [child] be dragged onto the signs.
class SignDragLayer extends StatefulWidget {
  const SignDragLayer({
    required this.controller,
    required this.enabled,
    required this.onDrop,
    required this.onMenu,
    required this.child,
    super.key,
  });

  /// Scrolls the signs: a drag near its edges moves it.
  final ScrollController controller;

  /// Whether a drag can start now.
  final ValueGetter<bool> enabled;
  final void Function(PreviewAction action, DragPlace dragged, DragPlace on)
  onDrop;

  /// The menu key on the sign of a branch, with where its menu goes.
  final void Function(DragPlace place, Offset at) onMenu;
  final Widget child;

  @override
  State<SignDragLayer> createState() => SignDragLayerState();
}

class SignDragLayerState extends State<SignDragLayer> {
  /// How far around a sign a drop still counts, and how near an edge scrolls.
  static const _reach = EdgeInsets.symmetric(horizontal: 50, vertical: 16);
  static const double _edge = 40;

  // One for the whole graph: a drag outlives the row it started from.
  late final ImmediateMultiDragGestureRecognizer _recognizer =
      ImmediateMultiDragGestureRecognizer(debugOwner: this)..onStart = _start;

  final Set<_DragHandleState> _handles = {};

  /// Tells the signs which one is up and which one is lit.
  final ValueNotifier<_Held?> _held = ValueNotifier(null);

  /// The pointer, in the coordinates of this layer.
  final ValueNotifier<Offset> _at = ValueNotifier(Offset.zero);
  Offset _global = Offset.zero;
  _DragHandleState? _pressed;
  EdgeDraggingAutoScroller? _scroller;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_aim);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_aim);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _scroller?.stopAutoScroll();
    _recognizer.dispose();
    _held.dispose();
    _at.dispose();
    super.dispose();
  }

  void _press(_DragHandleState handle, PointerDownEvent event) {
    if (!widget.enabled() || _held.value != null) return;
    _pressed = handle;
    _recognizer.addPointer(event);
  }

  Drag? _start(Offset global) {
    final from = _pressed;
    if (from == null || !from.mounted || _held.value != null) return null;
    final place = from.widget.place;
    final sign = from._rect;
    _scroller = EdgeDraggingAutoScroller(
      Scrollable.of(from.context),
      onScrollViewScrolled: _scrollOn,
      velocityScalar: 30,
    );
    HardwareKeyboard.instance.addHandler(_onKey);
    _held.value = _Held(
      dragged: place,
      picture: from.widget.picture ?? from.widget.child,
      grip: from.widget.picture == null
          ? global - sign.topLeft
          : const Offset(12, 12),
      size: from.widget.picture == null ? sign.size : null,
    );
    _move(global);
    return _SignDrag(this);
  }

  void _move(Offset global) {
    if (_held.value == null) return;
    _global = global;
    _at.value = (context.findRenderObject()! as RenderBox).globalToLocal(
      global,
    );
    _aim();
    _scrollOn();
  }

  void _scrollOn() {
    if (_held.value == null) return;
    _scroller?.startAutoScrollIfNecessary(
      Rect.fromCenter(center: _global, width: 1, height: _edge * 2),
    );
  }

  /// Lights the sign nearest to the pointer.
  void _aim() {
    final held = _held.value;
    if (held == null) return;
    _DragHandleState? nearest;
    var least = double.infinity;
    for (final handle in _handles) {
      if (!handle.widget.takes || !handle.mounted) continue;
      final place = handle.widget.place;
      if (place.end == held.dragged.end) continue;
      final rect = handle._rect;
      if (!_reach.inflateRect(rect).contains(_global)) continue;
      final away =
          (_global -
                  Offset(
                    _global.dx.clamp(rect.left, rect.right),
                    _global.dy.clamp(rect.top, rect.bottom),
                  ))
              .distance;
      if (away < least) (nearest, least) = (handle, away);
    }
    final over = nearest?.widget.place;
    if (over?.end == held.over?.end && over?.sha == held.over?.sha) return;
    _held.value = held.onto(over);
  }

  bool _onKey(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) return false;
    if (event is KeyDownEvent) _end();
    return true;
  }

  void _drop() {
    final held = _held.value;
    _end();
    if (held == null) return;
    final over = held.over;
    final action = held.drop?.action;
    if (over != null && action != null) {
      widget.onDrop(action, held.dragged, over);
    }
  }

  void _end() {
    _scroller?.stopAutoScroll();
    _scroller = null;
    _pressed = null;
    HardwareKeyboard.instance.removeHandler(_onKey);
    _held.value = null;
  }

  /// The branch of the sign at [global], or null.
  DragPlace? signAt(Offset global) {
    for (final handle in _handles) {
      final place = handle.widget.place;
      if (handle.widget.takes &&
          !place.isTag &&
          handle._rect.contains(global)) {
        return place;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => _DragScope(
    layer: this,
    child: Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned.fill(
          child: ValueListenableBuilder(
            valueListenable: _held,
            builder: (context, held, _) => held == null
                ? const SizedBox.shrink()
                : MouseRegion(
                    cursor: SystemMouseCursors.grabbing,
                    opaque: false,
                    hitTestBehavior: HitTestBehavior.translucent,
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomSingleChildLayout(
                          delegate: _UnderPointer(_at, held.grip),
                          child: _HeldSign(held: held),
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      ],
    ),
  );
}

/// What is up in the air, and over what.
final class _Held {
  const _Held({
    required this.dragged,
    required this.picture,
    required this.grip,
    this.size,
    this.over,
    this.drop,
  });

  final DragPlace dragged;
  final Widget picture;
  final Offset grip;
  final Size? size;
  final DragPlace? over;
  final ({PreviewAction? action, String? why})? drop;

  _Held onto(DragPlace? over) => _Held(
    dragged: dragged,
    picture: picture,
    grip: grip,
    size: size,
    over: over,
    drop: over == null ? null : dropOn(dragged, over),
  );
}

class _SignDrag extends Drag {
  _SignDrag(this.layer);

  final SignDragLayerState layer;

  @override
  void update(DragUpdateDetails details) {
    if (layer.mounted) layer._move(details.globalPosition);
  }

  @override
  void end(DragEndDetails details) {
    if (layer.mounted) layer._drop();
  }

  @override
  void cancel() {
    if (layer.mounted) layer._end();
  }
}

class _DragScope extends InheritedWidget {
  const _DragScope({required this.layer, required super.child});

  final SignDragLayerState layer;

  @override
  bool updateShouldNotify(_DragScope old) => layer != old.layer;
}

/// Keeps the sign where it was taken, and all of it inside the graph.
class _UnderPointer extends SingleChildLayoutDelegate {
  _UnderPointer(this.at, this.grip) : super(relayout: at);

  final ValueNotifier<Offset> at;
  final Offset grip;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final wanted = at.value - grip;
    return Offset(
      wanted.dx.clamp(0, math.max(0, size.width - childSize.width)),
      wanted.dy.clamp(0, math.max(0, size.height - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(_UnderPointer old) => old.at != at || old.grip != grip;
}

class _HeldSign extends StatelessWidget {
  const _HeldSign({required this.held});

  final _Held held;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final radii = AppRadii.of(context);
    final why = held.drop?.why;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radii.signRadius,
            boxShadow: [
              BoxShadow(
                color: palette.shadow,
                offset: const Offset(0, 8),
                blurRadius: 18,
                spreadRadius: -6,
              ),
            ],
          ),
          child: SizedBox.fromSize(
            size: held.size,
            child: ExcludeSemantics(child: held.picture),
          ),
        ),
        if (why != null)
          Container(
            constraints: const BoxConstraints(maxWidth: 260),
            margin: EdgeInsets.only(top: spacing.sm),
            padding: EdgeInsets.symmetric(
              horizontal: spacing.sm,
              vertical: spacing.xs,
            ),
            decoration: BoxDecoration(
              color: palette.warnBg,
              borderRadius: radii.controlRadius,
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(
                why,
                style: AppTypography.of(
                  context,
                ).meta.copyWith(color: palette.accentWarn),
              ),
            ),
          ),
      ],
    );
  }
}

/// A sign, or a stop, that can be dragged. Without a [SignDragLayer] around it
/// is only its [child].
class DragHandle extends StatefulWidget {
  const DragHandle({
    required this.place,
    required this.color,
    required this.child,
    super.key,
    this.takes = true,
    this.picture,
  });

  final DragPlace place;

  /// Colour of the light around it.
  final Color color;

  /// Whether something can be dropped on it.
  final bool takes;

  /// Shown under the pointer in place of [child].
  final Widget? picture;
  final Widget child;

  @override
  State<DragHandle> createState() => _DragHandleState();
}

class _DragHandleState extends State<DragHandle> {
  SignDragLayerState? _layer;

  Rect get _rect {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final layer = context
        .dependOnInheritedWidgetOfExactType<_DragScope>()
        ?.layer;
    if (layer == _layer) return;
    _layer?._handles.remove(this);
    _layer = layer?.._handles.add(this);
  }

  @override
  void dispose() {
    _layer?._handles.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layer = _layer;
    if (layer == null) return widget.child;
    final place = widget.place;
    final handle = Listener(
      behavior: widget.picture == null
          ? HitTestBehavior.deferToChild
          : HitTestBehavior.translucent,
      onPointerDown: place.isTag ? null : (e) => layer._press(this, e),
      child: ValueListenableBuilder(
        valueListenable: layer._held,
        child: widget.child,
        builder: (context, held, child) {
          bool isThis(DragPlace? other) =>
              other != null && other.end == place.end && other.sha == place.sha;
          final lit = isThis(held?.over) && held!.drop?.action != null;
          return CustomPaint(
            foregroundPainter: lit && widget.takes
                ? _Light(
                    widget.color.withValues(alpha: 0.4),
                    AppRadii.of(context).signRadius,
                  )
                : null,
            child: Opacity(
              opacity: widget.takes && isThis(held?.dragged) ? 0.35 : 1,
              child: child,
            ),
          );
        },
      ),
    );
    if (!widget.takes || place.isTag) return handle;
    // Before the row under it answers with its own menu.
    void openMenu() {
      if (!layer.widget.enabled()) return;
      layer.widget.onMenu(place, _rect.bottomLeft);
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): openMenu,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true): openMenu,
      },
      child: handle,
    );
  }
}

/// A line around a sign that can take what is over it.
class _Light extends CustomPainter {
  const _Light(this.color, this.radius);

  static const double _width = 3;
  static const double _gap = 2;

  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRRect(
    radius.toRRect(Offset.zero & size).inflate(_gap + _width / 2),
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _width,
  );

  @override
  bool shouldRepaint(_Light old) => old.color != color || old.radius != radius;
}
