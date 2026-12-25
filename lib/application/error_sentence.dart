import 'dart:async';

import 'package:flutter/services.dart';

/// What [error] says to a person: its words, without the name of the class
/// that Dart puts before them. It takes a text made from an error as well.
String errorSentence(Object error) {
  var words = switch (error) {
    TimeoutException(:final message) => message ?? 'It took too long.',
    PlatformException(:final message, :final code) => message ?? code,
    _ => '$error',
  }.trim();
  // An error wrapped in another brings both names.
  for (
    var name = _className.matchAsPrefix(words);
    name != null && name.end > 0;
    name = _className.matchAsPrefix(words)
  ) {
    words = words.substring(name.end);
  }
  return words.isEmpty || words.startsWith('Instance of ')
      ? 'Something went wrong.'
      : words;
}

final _className = RegExp(
  r'(?:[A-Z]\w*(?:Exception|Error)|Exception|Bad state|Invalid argument|'
  'Unsupported operation)'
  r'(?: ?\([^)]*\))?(?: after [\d:.]+)?(?::\s*|$)',
);
