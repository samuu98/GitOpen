import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class KeyCombinationCapture extends StatefulWidget {
  const KeyCombinationCapture({
    required this.onCaptured,
    required this.onCancel,
    super.key,
    this.initial,
  });
  final LogicalKeySet? initial;
  final void Function(LogicalKeySet) onCaptured;
  final VoidCallback onCancel;

  @override
  State<KeyCombinationCapture> createState() => _State();
}

class _State extends State<KeyCombinationCapture> {
  final _focusNode = FocusNode();
  LogicalKeySet? _captured;
  String? _error;

  @override
  void initState() {
    super.initState();
    _captured = widget.initial;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _focusNode.requestFocus(),
    );
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  bool _isModifier(LogicalKeyboardKey k) {
    return k == LogicalKeyboardKey.controlLeft ||
        k == LogicalKeyboardKey.controlRight ||
        k == LogicalKeyboardKey.shiftLeft ||
        k == LogicalKeyboardKey.shiftRight ||
        k == LogicalKeyboardKey.altLeft ||
        k == LogicalKeyboardKey.altRight ||
        k == LogicalKeyboardKey.metaLeft ||
        k == LogicalKeyboardKey.metaRight;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (_isModifier(key)) return KeyEventResult.handled;
    final modifiers = HardwareKeyboard.instance.logicalKeysPressed
        .where(_isModifier)
        .toSet();
    final keys = LogicalKeySet.fromSet({...modifiers, key});
    if (!isShortcut(keys)) {
      // These are for the dialog itself.
      switch (key) {
        case LogicalKeyboardKey.tab:
          return KeyEventResult.ignored;
        case LogicalKeyboardKey.escape:
          widget.onCancel();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
          if (_captured case final captured?) widget.onCaptured(captured);
          return KeyEventResult.handled;
      }
      setState(
        () => _error =
            'Hold Ctrl, Alt or the Windows key with another key, or press a '
            'function key.',
      );
      return KeyEventResult.handled;
    }
    setState(() {
      _captured = keys;
      _error = null;
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final typography = AppTypography.of(context);
    return AppDialog(
      title: 'Press a key combination',
      width: AppDialog.narrow,
      content: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        autofocus: true,
        child: Column(
          children: [
            Text(
              _describe(_captured),
              textAlign: TextAlign.center,
              style: typography.title.copyWith(color: p.fg0),
            ),
            if (_error case final error?) AppDialogError(error),
          ],
        ),
      ),
      actions: [
        AppButton.secondary(label: 'Cancel', onPressed: widget.onCancel),
        AppButton.primary(
          label: 'Save',
          onPressed: _captured == null
              ? null
              : () => widget.onCaptured(_captured!),
        ),
      ],
    );
  }

  String _describe(LogicalKeySet? set) =>
      set == null ? 'Press the keys…' : shortcutLabel(set);
}
