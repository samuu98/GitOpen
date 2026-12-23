import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The search field of the window frame: lens, text and a clear button while
/// there is text.
class SearchBox extends StatelessWidget {
  const SearchBox({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.onChanged,
    required this.onSubmitted,
    super.key,
    this.enabled = true,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;

  /// Also called, with an empty text, by the clear button.
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).body;
    final height = AppSpacing.of(context).compactControlHeight;
    return TextFieldTapRegion(
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.text : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? focusNode.requestFocus : null,
          child: ListenableBuilder(
            listenable: Listenable.merge([controller, focusNode]),
            builder: (context, _) => Container(
              height: height,
              padding: const EdgeInsets.only(left: 8),
              decoration: BoxDecoration(
                color: palette.bg3,
                borderRadius: AppRadii.of(context).controlRadius,
                border: Border.all(
                  color: focusNode.hasFocus
                      ? palette.interactionFocusRing
                      : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: Row(
                children: [
                  LineIcon(LineIcons.search, size: 15, color: palette.fg2),
                  const SizedBox(width: 7),
                  Expanded(
                    child: TextField(
                      controller: controller,
                      focusNode: focusNode,
                      enabled: enabled,
                      style: style.copyWith(color: palette.fg0),
                      cursorHeight: 15,
                      decoration: InputDecoration.collapsed(
                        hintText: hint,
                        hintStyle: style.copyWith(color: palette.fg2),
                      ).copyWith(hintMaxLines: 1),
                      onChanged: onChanged,
                      onSubmitted: (_) => onSubmitted(),
                    ),
                  ),
                  if (controller.text.isEmpty)
                    const SizedBox(width: 8)
                  else
                    AppIconButton(
                      icon: Icons.close,
                      tooltip: 'Clear',
                      size: height - 4,
                      onPressed: () {
                        controller.clear();
                        focusNode.requestFocus();
                        onChanged('');
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
