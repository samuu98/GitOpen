import 'dart:async';

import 'package:flutter/services.dart';

/// What [error] says to a person: one sentence when git could not get to a
/// remote repository, else its own words. It takes a text made from an error
/// as well.
String errorSentence(Object error) {
  final words = errorWords(error);
  return remoteTroubleIn(words) ?? words;
}

/// The words of [error], without the name of the class that Dart puts before
/// them.
String errorWords(Object error) {
  var words = switch (error) {
    TimeoutException(:final message) => message ?? 'It took too long.',
    PlatformException(:final message, :final code) => message ?? code,
    _ => '$error',
  }.trim();
  final late = words.startsWith('TimeoutException');
  // An error wrapped in another brings both names.
  for (
    var name = _className.matchAsPrefix(words);
    name != null && name.end > 0;
    name = _className.matchAsPrefix(words)
  ) {
    words = words.substring(name.end);
  }
  if (words.isEmpty && late) return 'It took too long.';
  return words.isEmpty || words.startsWith('Instance of ')
      ? 'Something went wrong.'
      : words;
}

/// Why git could not get to a remote repository, when [words] have what it says
/// then. Only at the start of a line: a hook or a file can say the same things.
String? remoteTroubleIn(String words) {
  final folder = _dubiousOwnership.firstMatch(words)?[1];
  if (folder != null) {
    return '$folder belongs to another user of this computer, so git leaves '
        'it alone. If you trust it, run the command shown in Activity.';
  }
  for (final (pattern, sentence) in _remoteTroubles) {
    if (pattern.hasMatch(words)) return sentence;
  }
  return null;
}

const remoteAccessDenied = 'The server refused access.';

final _dubiousOwnership = RegExp(
  r'^(?:git .*\): )?(?:remote: )?(?:fatal: )?'
  r"detected dubious ownership in repository at '(.+)'\s*$",
  multiLine: true,
);

/// From the most telling: git says several things about one failure.
final _remoteTroubles = [
  for (final (says, sentence) in [
    (
      [
        r'.*Permission denied \((?:publickey|password|keyboard|gssapi)',
        '(?:remote|ERROR): Permission to .+ denied',
        'remote: HTTP Basic: Access denied',
        'fatal: Authentication failed for ',
        'fatal: could not read (?:Username|Password) for ',
        '$_unable.*returned error: 40[13]',
      ],
      remoteAccessDenied,
    ),
    (
      [
        "fatal: repository '.*' not found",
        '(?:remote: |ERROR: )Repository not found',
        'remote: Not Found',
        '$_unable.*returned error: 404',
      ],
      'There is no repository at this address, or your account cannot see it.',
    ),
    (
      [
        "fatal: '.*' does not appear to be a git repository",
        "fatal: repository '.*' does not exist",
        r'fatal: .* not valid: is this a git repository\?',
      ],
      'There is no repository at this address.',
    ),
    (
      [
        '${_unable}Could not resolve host',
        'ssh: Could not resolve hostname ',
        'fatal: unable to look up ',
      ],
      'The server at this address was not found.',
    ),
    (
      [
        '$_unable.*Failed to connect',
        "$_unable.*Could(?: not|n't) connect to server",
        '$_unable.*timed out',
        '$_unable.*Connection (?:was )?(?:reset|refused)',
        '$_unable.*Network is unreachable',
        'ssh: connect to host ',
        'fatal: unable to connect to ',
      ],
      'There is no connection to the server.',
    ),
  ])
    // The command may come before the first line.
    (
      RegExp('^(?:git .*\\): )?(?:${says.join('|')})', multiLine: true),
      sentence,
    ),
];

const _unable = "fatal: unable to access '.*': ";

final _className = RegExp(
  r'(?:[A-Z]\w*(?:Exception|Error)|Exception|Bad state|Invalid argument|'
  'Unsupported operation)'
  r'(?: ?\([^)]*\))?(?: after [\d:.]+)?(?::\s*|$)',
);
