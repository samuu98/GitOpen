import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The combination as written on the keys: "Ctrl+Shift+B".
String shortcutLabel(LogicalKeySet binding) {
  final keys = LogicalKeyboardKey.collapseSynonyms(binding.keys);
  final modifiers = {
    LogicalKeyboardKey.control: 'Ctrl',
    LogicalKeyboardKey.alt: 'Alt',
    LogicalKeyboardKey.shift: 'Shift',
    LogicalKeyboardKey.meta: 'Meta',
  };
  return [
    for (final MapEntry(:key, value: label) in modifiers.entries)
      if (keys.contains(key)) label,
    for (final key in keys)
      if (!modifiers.containsKey(key))
        key.keyLabel.isNotEmpty ? key.keyLabel : key.debugName ?? '?',
  ].join('+');
}

/// [text] with its shortcut, as tooltips show it.
String withShortcut(String text, LogicalKeySet? binding) =>
    binding == null ? text : '$text (${shortcutLabel(binding)})';
