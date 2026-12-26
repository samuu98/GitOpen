import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

class AppAnimatedRow extends StatelessWidget {
  const AppAnimatedRow({
    required this.child,
    required this.selected,
    required this.onTap,
    super.key,
    this.semanticLabel,
    this.onSecondaryTapDown,
    this.height,
    this.padding,
    this.borderRadius,
    this.hoverColor,
    this.tooltip,
    this.autofocus = false,
    this.focusOnTap = false,
    this.instantSelection = false,
    this.visualStates = const {},
    this.focused,
    this.expanded,
  });

  final Widget child;
  final bool selected;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final GestureTapDownCallback? onSecondaryTapDown;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final Color? hoverColor;
  final String? tooltip;
  final bool autofocus;

  /// See [AppInteractiveSurface.focusOnTap].
  final bool focusOnTap;
  final bool instantSelection;
  final Set<WidgetState> visualStates;

  /// See [AppInteractiveSurface.focused] and [AppInteractiveSurface.expanded].
  final bool? focused;
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return AppInteractiveSurface(
      onTap: onTap,
      selected: selected,
      instantSelection: instantSelection,
      autofocus: autofocus,
      focusOnTap: focusOnTap,
      visualStates: visualStates,
      focused: focused,
      expanded: expanded,
      semanticLabel: semanticLabel,
      tooltip: tooltip,
      onSecondaryTapDown: onSecondaryTapDown,
      height: height,
      padding: padding ?? spacing.row,
      borderRadius: borderRadius ?? AppRadii.of(context).rowRadius,
      hoverColor: hoverColor,
      alignment: Alignment.centerLeft,
      child: (context, visual) => child,
    );
  }
}
