import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The resolved colors and opacity of one interactive surface.
@immutable
class AppInteractionVisual {
  const AppInteractionVisual({
    required this.background,
    required this.foreground,
    required this.border,
    required this.opacity,
  });

  final Color background;
  final Color foreground;
  final Color border;
  final double opacity;
}

/// Shared desktop pointer, keyboard, semantics and state-layer contract.
/// Domain colors are inputs; hover, press and focus are resolved consistently.
class AppInteractiveSurface extends StatefulWidget {
  const AppInteractiveSurface({
    required this.child,
    required this.onTap,
    super.key,
    this.semanticLabel,
    this.tooltip,
    this.selected = false,
    this.instantSelection = false,
    this.autofocus = false,
    this.onSecondaryTapDown,
    this.height,
    this.width,
    this.padding,
    this.hitPadding = EdgeInsets.zero,
    this.borderRadius,
    this.baseColor,
    this.hoverColor,
    this.selectedColor,
    this.foregroundColor,
    this.borderColor,
    this.borderWidth = 1,
    this.focusColor,
    this.visualStates = const {},
    this.alignment = Alignment.center,
    this.focusNode,
    this.focusOnTap = false,
    this.marked = false,
    this.focused,
    this.expanded,
  });

  final Widget Function(BuildContext context, AppInteractionVisual visual)
  child;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final String? tooltip;
  final bool selected;
  final bool instantSelection;
  final bool autofocus;

  /// Opens the menu of the surface: a right click, and the menu key or
  /// Shift+F10 while the surface or something in it has the focus.
  final FutureOr<void> Function(TapDownDetails)? onSecondaryTapDown;
  final double? height;
  final double? width;
  final EdgeInsetsGeometry? padding;
  final EdgeInsets hitPadding;
  final BorderRadius? borderRadius;
  final Color? baseColor;
  final Color? hoverColor;
  final Color? selectedColor;
  final Color? foregroundColor;
  final Color? borderColor;
  final double borderWidth;

  /// Replaces the shared focus ring where it would not show on [baseColor].
  final Color? focusColor;

  /// Additional visual states supplied by a parent or component gallery.
  final Set<WidgetState> visualStates;

  /// Null lets the surface shrink-wrap its child, as buttons do.
  final AlignmentGeometry? alignment;
  final FocusNode? focusNode;

  /// Leaves the focus on the surface after a click, as the rows of a list do,
  /// so the keys act on the row last clicked.
  final bool focusOnTap;

  /// Leaves the ground of the selection to the marker of its group.
  final bool marked;

  /// Set by a list that keeps the focus itself and says which row has it. The
  /// surface then takes none, and only tells screen readers.
  final bool? focused;

  /// Whether what the surface opens is open, when it opens something in place.
  final bool? expanded;

  /// Resolve a state set for themed controls and deterministic previews.
  static AppInteractionVisual resolve(
    AppPalette palette,
    Set<WidgetState> states, {
    Color? baseColor,
    Color? hoverColor,
    Color? selectedColor,
    Color? foregroundColor,
    Color? borderColor,
    Color? focusColor,
  }) {
    final disabled = states.contains(WidgetState.disabled);
    final selected = states.contains(WidgetState.selected);
    final hovered = states.contains(WidgetState.hovered);
    final pressed = states.contains(WidgetState.pressed);
    final focused = states.contains(WidgetState.focused);
    final accent = selectedColor ?? palette.bgAccent;
    // Not transparent black: the selection would turn grey as it fades.
    final base = selected ? accent : baseColor ?? accent.withValues(alpha: 0);
    if (disabled && baseColor != null) {
      // Turned off, a filled control loses its colour and not its words.
      return AppInteractionVisual(
        background: palette.bg3,
        foreground: palette.fg2,
        border: Colors.transparent,
        opacity: 1,
      );
    }
    final background = disabled
        ? base
        : pressed
        ? baseColor == null && !selected
              ? palette.interactionPressed
              : Color.lerp(base, palette.interactionPressed, 0.25)!
        : hovered
        ? selected
              ? palette.interactionSelectedHover
              : hoverColor ??
                    (baseColor == null
                        ? palette.interactionHover
                        : Color.lerp(base, palette.interactionHover, 0.2)!)
        : base;
    return AppInteractionVisual(
      background: background,
      foreground: disabled
          ? palette.interactionDisabledForeground
          : foregroundColor ?? palette.fg0,
      border: focused && !disabled
          ? focusColor ?? palette.interactionFocusRing
          : borderColor ?? Colors.transparent,
      opacity: disabled ? palette.interactionDisabledOpacity : 1,
    );
  }

  @override
  State<AppInteractiveSurface> createState() => _AppInteractiveSurfaceState();
}

class _AppInteractiveSurfaceState extends State<AppInteractiveSurface> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  /// The focus came from a click: it needs no ring.
  bool _clicked = false;
  FocusNode? _ownNode;

  FocusNode? get _node =>
      widget.focusNode ?? (widget.focusOnTap ? _ownNode ??= FocusNode() : null);

  bool get _enabled =>
      widget.onTap != null || widget.onSecondaryTapDown != null;

  /// Just turned on or off: the ground changes at once, as its words do.
  bool _turned = false;

  @override
  void didUpdateWidget(AppInteractiveSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _turned =
        widget.instantSelection && widget.selected != oldWidget.selected ||
        widget.baseColor != oldWidget.baseColor &&
            widget.foregroundColor != oldWidget.foregroundColor ||
        _enabled !=
            (oldWidget.onTap != null || oldWidget.onSecondaryTapDown != null);
  }

  @override
  void dispose() {
    _ownNode?.dispose();
    super.dispose();
  }

  void _takeFocus() {
    final node = _node!;
    if (node.hasPrimaryFocus) return;
    _clicked = true;
    node.requestFocus();
  }

  bool _menuOpen = false;

  Future<void> _showMenu(TapDownDetails details) async {
    if (_menuOpen) return;
    setState(() => _menuOpen = true);
    try {
      await widget.onSecondaryTapDown!(details);
    } finally {
      if (mounted) setState(() => _menuOpen = false);
    }
  }

  void _openMenu() {
    final box = context.findRenderObject()! as RenderBox;
    unawaited(
      _showMenu(
        TapDownDetails(
          globalPosition: box.localToGlobal(
            Offset(AppSpacing.of(context).xl, box.size.height),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final hasMenu = widget.onSecondaryTapDown != null;
    final enabled = _enabled;
    final states = <WidgetState>{
      if (!enabled) WidgetState.disabled,
      if (widget.selected) WidgetState.selected,
      if (_hovered) WidgetState.hovered,
      if (_pressed) WidgetState.pressed,
      if (_focused || _menuOpen) WidgetState.focused,
      ...widget.visualStates,
    };
    final visual = AppInteractiveSurface.resolve(
      AppPalette.of(context),
      states,
      baseColor: widget.baseColor,
      hoverColor: widget.hoverColor,
      selectedColor: widget.selectedColor,
      foregroundColor: widget.foregroundColor,
      borderColor: widget.borderColor,
      focusColor: widget.focusColor,
    );
    final radius = widget.borderRadius ?? AppRadii.of(context).controlRadius;
    final border = Border.all(
      color: visual.border,
      width: states.contains(WidgetState.focused) && enabled
          ? 1.5
          : widget.borderWidth,
    );
    final surface = Semantics(
      button: true,
      enabled: enabled,
      selected: states.contains(WidgetState.selected),
      focusable: widget.focused == null ? null : true,
      focused: widget.focused,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: Opacity(
          opacity: visual.opacity,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              focusNode: _node,
              // Set for a menu alone too: without it the ink takes no focus,
              // and the menu keys have nothing to act on.
              onTap: enabled
                  ? () {
                      if (widget.focusOnTap) _takeFocus();
                      onTap?.call();
                    }
                  : null,
              autofocus: widget.autofocus,
              canRequestFocus: enabled && widget.focused == null,
              excludeFromSemantics: true,
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              // The ink of the theme sparkles even when it is transparent.
              splashFactory: NoSplash.splashFactory,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
              borderRadius: radius,
              onHover: (value) => setState(() {
                _hovered = value;
                _turned = false;
              }),
              onHighlightChanged: (value) => setState(() => _pressed = value),
              onFocusChange: (value) => setState(() {
                _focused = value && !_clicked;
                if (!value) _clicked = false;
              }),
              child: GestureDetector(
                onSecondaryTapDown: hasMenu
                    ? (details) {
                        if (widget.focusOnTap) _takeFocus();
                        unawaited(_showMenu(details));
                      }
                    : null,
                child: Padding(
                  padding: widget.hitPadding,
                  child: AnimatedContainer(
                    duration: _turned
                        ? Duration.zero
                        : AppMotion.of(context).fast,
                    curve: AppMotion.of(context).curve,
                    height: widget.height,
                    width: widget.width,
                    // A menu ring must not move the row under the pointer.
                    padding: hasMenu
                        ? EdgeInsets.all(widget.borderWidth).add(
                            widget.padding ?? EdgeInsets.zero,
                          )
                        : widget.padding,
                    alignment: widget.alignment,
                    decoration: BoxDecoration(
                      color: widget.marked && widget.selected
                          ? Colors.transparent
                          : visual.background,
                      borderRadius: radius,
                      border: hasMenu ? null : border,
                    ),
                    foregroundDecoration: hasMenu
                        ? BoxDecoration(borderRadius: radius, border: border)
                        : null,
                    child: widget.child(context, visual),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final withMenuKeys = CallbackShortcuts(
      bindings: {
        if (hasMenu) ...{
          const SingleActivator(LogicalKeyboardKey.contextMenu): _openMenu,
          const SingleActivator(LogicalKeyboardKey.f10, shift: true): _openMenu,
        },
      },
      child: surface,
    );
    final tooltip = widget.tooltip;
    return tooltip == null
        ? withMenuKeys
        : Tooltip(message: tooltip, child: withMenuKeys);
  }
}
