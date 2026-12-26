import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A field that shows one of [options] and opens the others in the shared
/// menu, with the current one marked. As wide as its parent makes it.
class AppSelect<T> extends StatelessWidget {
  const AppSelect({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    super.key,
    this.content,
  });

  /// What is chosen here, for screen readers.
  final String label;
  final T value;

  /// What can be chosen, each with its name.
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  /// Draws an option where its name alone is not enough.
  final Widget Function(T option)? content;

  Future<void> _open(BuildContext field) async {
    final picked = await AppContextMenu.showFor<T>(
      field,
      matchWidth: true,
      entries: [
        for (final MapEntry(key: option, value: name) in options.entries)
          AppMenuItem(
            value: option,
            label: name,
            selected: option == value,
            content: content?.call(option),
          ),
      ],
    );
    if (picked != null && picked != value) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final name = options[value] ?? '';
    return CallbackShortcuts(
      bindings: {
        for (final key in const [
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowUp,
        ])
          SingleActivator(key, includeRepeats: false): () =>
              unawaited(_open(context)),
      },
      child: AppInteractiveSurface(
        onTap: () => unawaited(_open(context)),
        semanticLabel: '$label: $name',
        height: spacing.compactControlHeight,
        alignment: null,
        padding: EdgeInsets.only(left: spacing.sm, right: spacing.xs),
        baseColor: palette.bg1,
        hoverColor: palette.bg3,
        borderColor: palette.borderStrong,
        child: (context, visual) => Row(
          children: [
            Expanded(
              child: ExcludeSemantics(
                child:
                    content?.call(value) ??
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.of(
                        context,
                      ).body.copyWith(color: visual.foreground),
                    ),
              ),
            ),
            Icon(
              Icons.expand_more,
              size: spacing.regularIconSize,
              color: palette.fg2,
            ),
          ],
        ),
      ),
    );
  }
}
