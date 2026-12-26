import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The filter of a panel: a lens that opens into its field, over the title of
/// the panel. It opens by itself when the user types anywhere in the panel,
/// and closes on Esc or when it is left empty.
class ExpandingSearch extends StatefulWidget {
  const ExpandingSearch({
    required this.title,
    required this.hint,
    required this.controller,
    required this.lensFocus,
    required this.onChanged,
    required this.onSubmitted,
    required this.builder,
    super.key,
  });

  /// Shown while the field is closed.
  final String title;
  final String hint;
  final TextEditingController controller;
  final FocusNode lensFocus;
  final ValueChanged<String> onChanged;

  /// Enter, or the down arrow, in the field.
  final VoidCallback onSubmitted;

  /// The panel around the search.
  final Widget Function(BuildContext context, Widget search) builder;

  @override
  State<ExpandingSearch> createState() => _ExpandingSearchState();
}

class _ExpandingSearchState extends State<ExpandingSearch>
    with SingleTickerProviderStateMixin {
  /// The part of the movement where one lens becomes the other: they lie on
  /// each other then.
  static const _handover = Interval(0, 0.05);

  late final AnimationController _reveal = AnimationController(vsync: this);
  late final FocusNode _field = FocusNode(debugLabel: 'filter')
    ..addListener(_closeIfLeftEmpty);
  bool _open = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_closeIfLeftEmpty);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_closeIfLeftEmpty);
    _reveal.dispose();
    _field.dispose();
    super.dispose();
  }

  void _setOpen({required bool open}) {
    if (open == _open) return;
    setState(() => _open = open);
    final motion = AppMotion.of(context);
    (open
            ? _reveal.animateTo(1, duration: motion.normal, curve: motion.curve)
            : _reveal.animateBack(
                0,
                duration: motion.fast,
                curve: motion.curve,
              ))
        .ignore();
  }

  void _openField() {
    _setOpen(open: true);
    _field.requestFocus();
  }

  void _closeIfLeftEmpty() {
    // The field also loses the focus, to have it back, with the window.
    final state = SchedulerBinding.instance.lifecycleState;
    if (_field.hasFocus ||
        widget.controller.text.isNotEmpty ||
        (state != null && state != AppLifecycleState.resumed)) {
      return;
    }
    _setOpen(open: false);
  }

  void _dismiss() {
    if (widget.controller.text.isNotEmpty) {
      widget.controller.clear();
      widget.onChanged('');
    }
    _setOpen(open: false);
    widget.lensFocus.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final typed = event.character;
    if (event is KeyUpEvent ||
        _field.hasFocus ||
        typed == null ||
        typed.trim().isEmpty ||
        typed.codeUnitAt(0) < 0x20 ||
        typed.codeUnitAt(0) == 0x7f) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    // Both together are AltGr, which writes.
    if (keys.isMetaPressed || keys.isControlPressed != keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final text = widget.controller.text + typed;
    _openField();
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    widget.onChanged(text);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: widget.builder(context, _buildSearch(context)),
  );

  Widget _buildSearch(BuildContext context) {
    final palette = AppPalette.of(context);
    final height = AppSpacing.of(context).compactControlHeight;
    final closed = ReverseAnimation(_reveal);
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              ignoring: _open,
              child: ExcludeSemantics(
                excluding: _open,
                child: ExcludeFocusTraversal(
                  excluding: _open,
                  child: Row(
                    children: [
                      Expanded(
                        child: FadeTransition(
                          opacity: closed,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 6, top: 1),
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.of(
                                context,
                              ).bodyStrong.copyWith(color: palette.fg0),
                            ),
                          ),
                        ),
                      ),
                      FadeTransition(
                        opacity: closed.drive(
                          CurveTween(curve: _handover.flipped),
                        ),
                        child: AppInteractiveSurface(
                          onTap: _openField,
                          focusNode: widget.lensFocus,
                          tooltip: widget.hint,
                          semanticLabel: widget.hint,
                          width: height,
                          height: height,
                          hoverColor: palette.bg4,
                          foregroundColor: palette.fg2,
                          child: (context, visual) => LineIcon(
                            LineIcons.search,
                            size: SearchBox.lensSize,
                            color: visual.foreground,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_open,
              child: ExcludeSemantics(
                excluding: !_open,
                child: AnimatedBuilder(
                  animation: _reveal,
                  builder: (context, field) => _reveal.isDismissed && !_open
                      ? const SizedBox.shrink()
                      : field!,
                  child: _buildField(context, height),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildField(BuildContext context, double height) => LayoutBuilder(
    builder: (context, constraints) {
      final radius = AppRadii.of(context).controlRadius;
      // The lens of the field leaves from the one of the button.
      final start =
          constraints.maxWidth -
          (height + SearchBox.lensSize) / 2 -
          SearchBox.lensLeft;
      return AnimatedBuilder(
        animation: _reveal,
        builder: (context, field) {
          final left = start * (1 - _reveal.value);
          return Opacity(
            opacity: _handover.transform(_reveal.value),
            child: Stack(
              children: [
                ClipRRect(
                  borderRadius: radius,
                  child: Transform.translate(
                    offset: Offset(left, 0),
                    child: field,
                  ),
                ),
                // The ring of the field, whose right end is still outside.
                if (_field.hasFocus && left > 0)
                  Positioned(
                    left: left,
                    top: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: radius,
                          border: Border.all(
                            color: AppPalette.of(context).interactionFocusRing,
                            width: SearchBox.borderWidth,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
        child: RepaintBoundary(
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowDown):
                  widget.onSubmitted,
              const SingleActivator(LogicalKeyboardKey.escape): _dismiss,
            },
            child: SearchBox(
              controller: widget.controller,
              focusNode: _field,
              hint: widget.hint,
              // The letter that opened it must survive the next one.
              selectAllOnFocus: false,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmitted,
            ),
          ),
        ),
      );
    },
  );
}
