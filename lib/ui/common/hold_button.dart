import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Confirms what cannot be taken back lightly: the mouse must hold it until it
/// is full. Letting go early, leaving it or losing the window empties it.
///
/// Enter, Space, screen readers and reduced motion press it as any button.
class HoldButton extends StatefulWidget {
  const HoldButton({
    required this.label,
    required this.onConfirmed,
    this.quiet = false,
    super.key,
  });

  /// What it does, as a button says it: "Discard".
  final String label;
  final VoidCallback onConfirmed;
  final bool quiet;

  /// What the button says when it must be held.
  static String heldLabel(String label) =>
      'Hold to ${label[0].toLowerCase()}${label.substring(1)}';

  @override
  State<HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<HoldButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _held;
  late final AppLifecycleListener _window;

  /// The pointer is on its way down or up, so the tap it makes is no key.
  bool _byPointer = false;
  bool _confirmed = false;

  @override
  void initState() {
    super.initState();
    _held = AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status.isCompleted) _confirm();
      });
    _window = AppLifecycleListener(onInactive: _release, onHide: _release);
  }

  @override
  void dispose() {
    _window.dispose();
    _held.dispose();
    super.dispose();
  }

  void _confirm() {
    // Not once the dialog around it is already leaving.
    if (_confirmed || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _confirmed = true;
    widget.onConfirmed();
  }

  void _press(PointerDownEvent event) {
    _byPointer = true;
    if (event.buttons & kPrimaryButton == 0) return;
    _held.animateTo(1, duration: AppMotion.of(context).hold).ignore();
  }

  void _release() {
    if (_held.isDismissed || _held.isCompleted) return;
    _held.animateBack(0, duration: AppMotion.of(context).normal).ignore();
  }

  void _lift() {
    _release();
    // The tap comes with this same event.
    scheduleMicrotask(() => _byPointer = false);
  }

  void _follow(PointerMoveEvent event) {
    final box = context.findRenderObject()! as RenderBox;
    if (!box.size.contains(box.globalToLocal(event.position))) _release();
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.of(context).hold == Duration.zero) {
      return AppButton.danger(
        quiet: widget.quiet,
        label: widget.label,
        onPressed: _confirm,
      );
    }
    return Listener(
      onPointerDown: _press,
      onPointerMove: _follow,
      onPointerUp: (_) => _lift(),
      onPointerCancel: (_) => _lift(),
      child: AppButton.danger(
        label: HoldButton.heldLabel(widget.label),
        semanticLabel: widget.label,
        quiet: widget.quiet,
        fill: _held,
        onPressed: () {
          if (!_byPointer) _confirm();
        },
      ),
    );
  }
}
