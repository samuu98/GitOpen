import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Spec for a single entry in [AppContextMenu]. Either a normal item or a
/// divider.
sealed class AppContextMenuEntry<T> {
  const AppContextMenuEntry();
}

class AppMenuItem<T> extends AppContextMenuEntry<T> {
  const AppMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.danger = false,
    this.enabled = true,
    this.selected = false,
    this.shortcut,
    this.content,
  });
  final T value;
  final String label;
  final IconData? icon;
  final bool danger;
  final bool enabled;

  /// The current choice: marked, and where the keyboard starts.
  final bool selected;
  final String? shortcut;

  /// Drawn in place of [label], which stays what is typed and read aloud.
  final Widget? content;
}

class AppMenuDivider<T> extends AppContextMenuEntry<T> {
  const AppMenuDivider({this.more = false});

  final bool more;
}

/// Keeps the first four relevant actions in reach. Other actions retain
/// their groups, with destructive choices in a separate last group.
List<AppContextMenuEntry<T>> prioritizeMenu<T>(
  List<AppContextMenuEntry<T>> entries,
  List<T> preferred,
) {
  final items = entries.whereType<AppMenuItem<T>>().toList();
  final first = <AppMenuItem<T>>{
    for (final value in preferred)
      for (final item in items)
        if (!item.danger && item.value == value) item,
    ...items.where((item) => !item.danger),
  }.take(4).toList();
  final result = <AppContextMenuEntry<T>>[...first];
  // "More" in place of a single choice would save nothing.
  if (items.length > 5) result.add(const AppMenuDivider(more: true));
  var divide = false;
  for (final entry in entries) {
    if (entry is AppMenuDivider<T>) {
      divide = true;
    } else if (entry is AppMenuItem<T> &&
        !entry.danger &&
        !first.contains(entry)) {
      if (divide && result.last is AppMenuItem<T>) {
        result.add(const AppMenuDivider());
      }
      result.add(entry);
      divide = false;
    }
  }
  final danger = items.where((item) => item.danger);
  if (danger.isNotEmpty) {
    if (result.isNotEmpty && result.last is AppMenuItem<T>) {
      result.add(const AppMenuDivider());
    }
    result.addAll(danger);
  }
  return result;
}

/// The one menu of the app: context menus, the menus of buttons and the lists
/// of select fields. It grows from the pointer or from the corner of its
/// button, and closes faster than it opens.
class AppContextMenu {
  /// Opens the menu at the pointer.
  static Future<T?> show<T>(
    BuildContext context, {
    required Offset globalPosition,
    required List<AppContextMenuEntry<T>> entries,
  }) => showChanging(
    context,
    globalPosition: globalPosition,
    entries: ValueNotifier(entries),
  );

  /// The same for [entries] that change while it is open: always as many, in
  /// the same order, so that none moves under the pointer.
  static Future<T?> showChanging<T>(
    BuildContext context, {
    required Offset globalPosition,
    required ValueListenable<List<AppContextMenuEntry<T>>> entries,
  }) => _open(context, globalPosition & Size.zero, entries);

  /// Opens the menu of the button [context] belongs to: under it, or above it
  /// near the bottom of the window. It is never narrower than the button when
  /// [matchWidth] is set, as the list of a select field.
  static Future<T?> showFor<T>(
    BuildContext context, {
    required List<AppContextMenuEntry<T>> entries,
    bool matchWidth = false,
  }) {
    final box = context.findRenderObject()! as RenderBox;
    return _open(
      context,
      box.localToGlobal(Offset.zero) & box.size,
      ValueNotifier(entries),
      minWidth: matchWidth ? box.size.width : 0,
    );
  }

  static Future<T?> _open<T>(
    BuildContext context,
    Rect anchor,
    ValueListenable<List<AppContextMenuEntry<T>>> entries, {
    double minWidth = 0,
  }) {
    final navigator = Navigator.of(context);
    final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
    final motion = AppMotion.of(context);
    return navigator.push(
      _MenuRoute<T>(
        entries: entries,
        anchor: overlay.globalToLocal(anchor.topLeft) & anchor.size,
        minWidth: minWidth,
        curve: motion.curve,
        transitionDuration: motion.normal,
        reverseTransitionDuration: motion.fast,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
      ),
    );
  }
}

class _MenuRoute<T> extends PopupRoute<T> {
  _MenuRoute({
    required this.entries,
    required this.anchor,
    required this.minWidth,
    required this.curve,
    required this.transitionDuration,
    required this.reverseTransitionDuration,
    required this.barrierLabel,
    required this.themes,
  });

  final ValueListenable<List<AppContextMenuEntry<T>>> entries;
  final Rect anchor;
  final double minWidth;
  final Curve curve;
  final CapturedThemes themes;

  @override
  final Duration transitionDuration;
  @override
  final Duration reverseTransitionDuration;
  @override
  final String barrierLabel;
  @override
  bool get barrierDismissible => true;
  @override
  Color? get barrierColor => null;

  CurvedAnimation? _growth;

  @override
  Animation<double> createAnimation() => _growth = CurvedAnimation(
    parent: super.createAnimation(),
    curve: curve,
    reverseCurve: curve.flipped,
  );

  @override
  void dispose() {
    _growth?.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    Flow(
      delegate: _MenuFlow(anchor: anchor, growth: animation),
      children: [
        ValueListenableBuilder(
          valueListenable: entries,
          builder: (context, entries, _) =>
              _Menu<T>(entries: entries, minWidth: minWidth),
        ),
      ],
    ),
  );
}

/// How far from full size a surface starts when it grows from its corner.
const double _leastScale = 0.6;

/// The scale and the opacity of a surface that has grown by [t].
({double scale, double opacity}) _grown(double t) => (
  scale: _leastScale + (1 - _leastScale) * t,
  opacity: min(1, t * 2),
);

/// Places the menu next to [anchor] inside the window, and grows it from the
/// corner that touches it. All of it happens while painting: the menu is laid
/// out once.
class _MenuFlow extends FlowDelegate {
  _MenuFlow({required this.anchor, required this.growth})
    : super(repaint: growth);

  final Rect anchor;
  final Animation<double> growth;

  /// The side it grows to, which stays when an entry gets a longer name.
  bool? _fromRight;

  static const double _margin = 8;
  static const double _maxWidth = 460;

  /// Between a button and its menu; a pointer has none.
  double get _gap => anchor.isEmpty ? 0 : 4;

  double _roomBelow(Size window) =>
      window.height - _margin - anchor.bottom - _gap;
  double get _roomAbove => anchor.top - _gap - _margin;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) {
    final window = constraints.biggest;
    return BoxConstraints(
      maxWidth: max(0, min(max(_maxWidth, anchor.width), window.width - 16)),
      // A button stays in sight above or below its menu, which scrolls.
      maxHeight: max(
        0,
        anchor.isEmpty
            ? window.height - 2 * _margin
            : max(_roomBelow(window), _roomAbove),
      ),
    );
  }

  @override
  void paintChildren(FlowPaintingContext context) {
    final window = context.size;
    final menu = context.getChildSize(0)!;
    final fromRight = _fromRight ??=
        anchor.left + menu.width > window.width - _margin &&
        anchor.right - menu.width >= _margin;
    final above = menu.height > _roomBelow(window) && menu.height <= _roomAbove;
    double inside(double at, double length, double available) =>
        at.clamp(_margin, max(_margin, available - _margin - length));
    final corner = Offset(
      fromRight ? anchor.right : anchor.left,
      above ? anchor.top - _gap : anchor.bottom + _gap,
    );
    final left = inside(
      fromRight ? corner.dx - menu.width : corner.dx,
      menu.width,
      window.width,
    ).roundToDouble();
    final top = inside(
      above ? corner.dy - menu.height : corner.dy,
      menu.height,
      window.height,
    ).roundToDouble();
    final origin = Offset(
      (corner.dx - left).clamp(0, menu.width),
      (corner.dy - top).clamp(0, menu.height),
    );
    final (:scale, :opacity) = _grown(growth.value);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(
        left + origin.dx * (1 - scale),
        top + origin.dy * (1 - scale),
        0,
      )..scaleByDouble(scale, scale, 1, 1),
      opacity: opacity,
    );
  }

  @override
  bool shouldRelayout(_MenuFlow oldDelegate) => anchor != oldDelegate.anchor;

  @override
  bool shouldRepaint(_MenuFlow oldDelegate) =>
      anchor != oldDelegate.anchor || growth != oldDelegate.growth;
}

/// The entries, with the keys that move among them.
class _Menu<T> extends StatefulWidget {
  const _Menu({required this.entries, required this.minWidth});

  final List<AppContextMenuEntry<T>> entries;
  final double minWidth;

  @override
  State<_Menu<T>> createState() => _MenuState<T>();
}

class _MenuState<T> extends State<_Menu<T>> {
  /// How long a pause makes the next letter start a new word.
  static const _typingPause = Duration(milliseconds: 700);

  List<AppMenuItem<T>> get _items =>
      widget.entries.whereType<AppMenuItem<T>>().toList();
  late final List<FocusNode> _nodes = [
    for (final item in _items) FocusNode(debugLabel: 'menu ${item.label}'),
  ];
  final _more = FocusNode(debugLabel: 'menu More');
  bool _expanded = false;

  int get _fold => _expanded
      ? -1
      : widget.entries.indexWhere(
          (entry) => entry is AppMenuDivider<T> && entry.more,
        );

  void _reveal(int index) {
    if (_fold >= 0) setState(() => _expanded = true);
    _nodes[index].requestFocus();
  }

  String _typed = '';
  Duration _typedAt = Duration.zero;

  @override
  void initState() {
    super.initState();
    final current = _items.indexWhere((item) => item.selected);
    if (current >= 0) {
      _expanded = true;
      _nodes[current].requestFocus();
    }
  }

  @override
  void dispose() {
    _more.dispose();
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  int get _at => _nodes.indexWhere((node) => node.hasFocus);

  void _choose(AppMenuItem<T> item) {
    // A second click while it closes must not close what is under it.
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.pop(context, item.value);
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || _items.isEmpty) return KeyEventResult.ignored;
    // The key that opened the menu, still held down, must not choose.
    if (event is KeyRepeatEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.space)) {
      return KeyEventResult.handled;
    }
    final fold = _fold;
    final at = _more.hasFocus ? fold : _at;
    final last = fold < 0 ? _items.length - 1 : fold;
    if (_more.hasFocus && event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _reveal(fold);
      return KeyEventResult.handled;
    }
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => at == last ? 0 : at + 1,
      LogicalKeyboardKey.arrowUp => at <= 0 ? last : at - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => last,
      _ => null,
    };
    if (to != null) {
      (to == fold ? _more : _nodes[to]).requestFocus();
      return KeyEventResult.handled;
    }
    return _type(event, at);
  }

  /// Goes to the next entry that begins with what is being typed; the same
  /// letter again goes to the one after.
  KeyEventResult _type(KeyEvent event, int at) {
    final letter = event.character?.toLowerCase();
    final keyboard = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        letter == null ||
        letter.trim().isEmpty ||
        letter.codeUnitAt(0) < 0x20 ||
        keyboard.isMetaPressed ||
        keyboard.isControlPressed != keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final fresh = event.timeStamp - _typedAt > _typingPause;
    _typedAt = event.timeStamp;
    _typed = fresh || _typed == letter ? letter : _typed + letter;
    // A longer word may still be the entry it already is on.
    final from = _typed.length == 1 ? at + 1 : max(0, at);
    for (var i = 0; i < _items.length; i++) {
      final index = (from + i) % _items.length;
      if (_items[index].label.toLowerCase().startsWith(_typed)) {
        if (_fold >= 0 && index >= _fold) {
          _reveal(index);
        } else {
          _nodes[index].requestFocus();
        }
        break;
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final fold = _fold;
    final visible = fold < 0 ? widget.entries : widget.entries.take(fold);
    var next = 0;
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: 'Menu',
      child: Focus(
        autofocus: !_items.any((item) => item.selected),
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: widget.minWidth),
          child: IntrinsicWidth(
            child: DecoratedBox(
              decoration: floatingDecoration(context),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final entry in visible)
                        if (entry is AppMenuItem<T>)
                          _MenuEntry(
                            item: entry,
                            focusNode: _nodes[next++],
                            onChosen: () => _choose(entry),
                          )
                        else
                          Divider(
                            height: 9,
                            thickness: 1,
                            color: palette.border,
                          ),
                      if (fold >= 0)
                        _MenuEntry(
                          item: const AppMenuItem(
                            value: null,
                            label: 'More',
                            icon: Icons.expand_more,
                          ),
                          focusNode: _more,
                          onChosen: () => _reveal(fold),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The ground of what floats over the window.
BoxDecoration floatingDecoration(BuildContext context) {
  final palette = AppPalette.of(context);
  return BoxDecoration(
    color: palette.bg2,
    borderRadius: AppRadii.of(context).panelRadius,
    border: Border.all(color: palette.border),
    boxShadow: [
      BoxShadow(
        color: palette.shadow,
        blurRadius: 16,
        offset: const Offset(0, 6),
      ),
    ],
  );
}

class _MenuEntry extends StatefulWidget {
  const _MenuEntry({
    required this.item,
    required this.focusNode,
    required this.onChosen,
  });

  final AppMenuItem<Object?> item;
  final FocusNode focusNode;
  final VoidCallback onChosen;

  @override
  State<_MenuEntry> createState() => _MenuEntryState();
}

class _MenuEntryState extends State<_MenuEntry> {
  bool _focused = false;
  bool _pressed = false;

  void _onFocus(bool focused) {
    setState(() => _focused = focused);
    if (!focused) return;
    // The first time, before the menu has a size to scroll in.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final entry = context.mounted ? context.findRenderObject() : null;
      if (entry == null) return;
      final position = Scrollable.of(context).position;
      for (final policy in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        position.ensureVisible(entry, alignmentPolicy: policy).ignore();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final choose = item.enabled ? widget.onChosen : null;
    return Semantics(
      button: true,
      enabled: item.enabled,
      selected: item.selected,
      focusable: true,
      focused: _focused,
      label: item.label,
      onTap: choose,
      excludeSemantics: true,
      child: FocusableActionDetector(
        // An entry that is off takes the focus too, to be read aloud.
        focusNode: widget.focusNode,
        mouseCursor: item.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onFocusChange: _onFocus,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => choose?.call(),
          ),
        },
        child: MouseRegion(
          // Only when the pointer moves, not when the list scrolls under it.
          onHover: (_) {
            if (!_focused) widget.focusNode.requestFocus();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapCancel: () => setState(() => _pressed = false),
            onTapUp: (_) => setState(() => _pressed = false),
            onTap: choose,
            child: AppContextMenuRow(
              label: item.label,
              icon: item.icon,
              danger: item.danger,
              enabled: item.enabled,
              selected: item.selected,
              content: item.content,
              visualStates: {
                if (_focused) WidgetState.hovered,
                if (_pressed) WidgetState.pressed,
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Visual row used by menus and interaction previews.
class AppContextMenuRow extends StatelessWidget {
  const AppContextMenuRow({
    required this.label,
    required this.icon,
    required this.danger,
    required this.enabled,
    required this.selected,
    super.key,
    this.content,
    this.visualStates = const {},
  });
  final String label;
  final IconData? icon;
  final bool danger;
  final bool enabled;
  final bool selected;
  final Widget? content;
  final Set<WidgetState> visualStates;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final visual = AppInteractiveSurface.resolve(
      palette,
      {
        if (!enabled) WidgetState.disabled,
        if (selected) WidgetState.selected,
        ...visualStates,
      },
      foregroundColor: danger ? palette.accentErr : palette.fg0,
    );
    // The keyboard stops on an entry that is off too, and it must show.
    final ground = !enabled && visualStates.contains(WidgetState.hovered)
        ? palette.interactionHover
        : visual.background;
    return Container(
      constraints: BoxConstraints(minHeight: spacing.menuRowHeight),
      decoration: BoxDecoration(
        color: ground,
        borderRadius: AppRadii.of(context).signRadius,
        border: Border.all(color: visual.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: spacing.regularIconSize,
              color: enabled
                  ? palette.fg2
                  : palette.interactionDisabledForeground,
            ),
            SizedBox(width: spacing.sm),
          ],
          Expanded(
            child:
                content ??
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: visual.foreground),
                ),
          ),
          SizedBox(width: spacing.sm),
          // The mark is not the colour alone.
          if (selected)
            Icon(
              Icons.check,
              size: spacing.regularIconSize,
              color: palette.onAdded,
            )
          else
            SizedBox(width: spacing.regularIconSize),
        ],
      ),
    );
  }
}

/// Puts [child] under what opened it, growing from the corner they share: its
/// left one or, with [toLeft], its right one. A CompositedTransformFollower
/// would do the same, but a tooltip in one of those cannot find its place.
class GrowUnder extends StatelessWidget {
  const GrowUnder({
    required this.opener,
    required this.gap,
    required this.child,
    required this.onHidden,
    super.key,
    this.toLeft = false,
  });

  final OverlayChildLayoutInfo opener;
  final double gap;
  final bool toLeft;
  final Widget? child;
  final VoidCallback onHidden;

  @override
  Widget build(BuildContext context) {
    final box = MatrixUtils.transformRect(
      opener.childPaintTransform,
      Offset.zero & opener.childSize,
    );
    return Stack(
      children: [
        Positioned(
          left: toLeft ? null : box.left,
          right: toLeft ? opener.overlaySize.width - box.right : null,
          top: box.bottom + gap,
          child: ReversibleSurface(
            onHidden: onHidden,
            builder: (context, t, child) {
              final (:opacity, :scale) = _grown(t);
              return Opacity(
                opacity: opacity,
                child: Transform.scale(
                  alignment: toLeft ? Alignment.topRight : Alignment.topLeft,
                  scale: scale,
                  child: child,
                ),
              );
            },
            child: child,
          ),
        ),
      ],
    );
  }
}

/// Keeps one surface alive through dismissal, even if it reopens halfway.
class ReversibleSurface extends StatefulWidget {
  const ReversibleSurface({
    required this.child,
    required this.builder,
    this.onHidden,
    super.key,
  });

  final Widget? child;
  final ValueWidgetBuilder<double> builder;
  final VoidCallback? onHidden;

  @override
  State<ReversibleSurface> createState() => _ReversibleSurfaceState();
}

class _ReversibleSurfaceState extends State<ReversibleSurface>
    with SingleTickerProviderStateMixin {
  late final AnimationController _growth;
  Widget? _last;
  bool? _shown;
  FocusNode? _returnTo;

  @override
  void initState() {
    super.initState();
    _growth = AnimationController(vsync: this);
  }

  @override
  void dispose() {
    _growth.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    final show = widget.child != null;
    if (show) _last = widget.child;
    if (_shown != show ||
        motion.normal == Duration.zero && _growth.isAnimating) {
      _shown = show;
      if (show) {
        // A reversal keeps the same child, so autofocus will not run again.
        if (_returnTo case final node?) {
          _returnTo = null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                widget.child != null &&
                (node.context?.mounted ?? false)) {
              node.requestFocus();
            }
          });
        }
        _growth
            .animateTo(1, duration: motion.normal, curve: motion.curve)
            .ignore();
      } else if (_last != null || widget.onHidden != null) {
        final focus = FocusManager.instance.primaryFocus;
        if (focus?.context
                ?.findAncestorStateOfType<_ReversibleSurfaceState>() ==
            this) {
          _returnTo = focus;
        }
        _growth.animateBack(0, duration: motion.fast, curve: motion.curve).then(
          (_) {
            if (!mounted || widget.child != null) return;
            setState(() => _last = null);
            widget.onHidden?.call();
          },
        ).ignore();
      }
    }
    if (_last == null || !show && _growth.isDismissed) {
      _returnTo = null;
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      ignoring: !show,
      child: ExcludeFocus(
        excluding: !show,
        child: ValueListenableBuilder(
          valueListenable: _growth,
          builder: (context, t, child) => !show && t == 0
              ? const SizedBox.shrink()
              : widget.builder(context, t, child),
          child: RepaintBoundary(child: _last),
        ),
      ),
    );
  }
}
