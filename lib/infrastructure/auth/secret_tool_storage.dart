import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/infrastructure/auth/auth_storage.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

/// Why the desktop's secret service did not serve a request.
enum SecretToolFailure {
  missingCommand(
    'Saved accounts need the secret-tool command. Install the '
    'libsecret-tools (or libsecret) package and try again.',
  ),
  unavailable(
    'No secret service answered. Start GNOME Keyring, KWallet or another '
    'Secret Service provider and try again.',
  ),
  unlockRefused(
    'The keyring is locked. Unlock it and try again.',
  ),
  absent(
    'The keyring no longer returns this account, so its deletion could not '
    'be confirmed.',
  );

  const SecretToolFailure(this.message);
  final String message;
}

final class SecretToolException implements Exception {
  const SecretToolException(this.failure);
  final SecretToolFailure failure;

  @override
  String toString() => failure.message;
}

typedef SecretToolStarter =
    Future<Process> Function(String executable, List<String> args);

/// Stores accounts in the desktop's secret service through libsecret's
/// `secret-tool`. Attributes and label are readable without unlocking the
/// keyring, so they carry only the opaque account id; the account itself goes
/// through stdin. Output is never logged.
final class SecretToolStorage implements AuthStorage {
  SecretToolStorage({
    SecretToolStarter startProcess = _start,
    Duration timeLimit = const Duration(seconds: 30),
  }) : _startProcess = startProcess,
       _timeLimit = timeLimit;

  final SecretToolStarter _startProcess;

  /// Long enough to type a keyring password, short enough not to wedge a
  /// network command that waits for the account.
  final Duration _timeLimit;

  static Future<Process> _start(String executable, List<String> args) =>
      Process.start(executable, args, environment: const {'LC_ALL': 'C'});

  List<String> _attributes(String key) => [
    'application',
    'gitopen',
    'profile',
    key.split(':').last,
  ];

  @override
  Future<String?> read(String key) async {
    final found = await _run(['lookup', ..._attributes(key)]);
    if (found.exitCode == 0) return found.out;
    _throwReported(found.err);
    // A silent failure is either an absent item or an unlock the user
    // refused; only the second still shows up in a search.
    final search = await _run(['search', ..._attributes(key)]);
    if (search.out.trim().isNotEmpty || search.err.contains('attribute.')) {
      throw const SecretToolException(SecretToolFailure.unlockRefused);
    }
    _throwReported(search.err);
    return null;
  }

  @override
  Future<void> write(String key, String value) async {
    final result = await _run([
      'store',
      '--label=GitOpen account',
      ..._attributes(key),
    ], input: value);
    if (result.exitCode == 0) return;
    _throwReported(result.err);
    throw const SecretToolException(SecretToolFailure.unlockRefused);
  }

  @override
  Future<void> delete(String key) async {
    // `clear` skips locked items; reading first unlocks this one.
    if (await read(key) == null) {
      throw const SecretToolException(SecretToolFailure.absent);
    }
    final result = await _run(['clear', ..._attributes(key)]);
    if (result.exitCode == 0) return;
    _throwReported(result.err);
    throw const SecretToolException(SecretToolFailure.unlockRefused);
  }

  void _throwReported(String error) {
    if (error.trim().isEmpty) return;
    final locked = RegExp('locked|dismissed|denied|cancel').hasMatch(
      error.toLowerCase(),
    );
    throw SecretToolException(
      locked ? SecretToolFailure.unlockRefused : SecretToolFailure.unavailable,
    );
  }

  Future<({int exitCode, String out, String err})> _run(
    List<String> args, {
    String input = '',
  }) async {
    final Process process;
    try {
      process = await _startProcess('secret-tool', args);
    } on ProcessException {
      throw const SecretToolException(SecretToolFailure.missingCommand);
    }
    try {
      final (exitCode, out, err, _) = await (
        process.exitCode,
        process.stdout.transform(utf8.decoder).join(),
        process.stderr.transform(utf8.decoder).join(),
        writeGitInput(process, utf8.encode(input)),
      ).wait.timeout(_timeLimit);
      return (exitCode: exitCode, out: out, err: err);
    } on TimeoutException {
      process.kill();
      throw const SecretToolException(SecretToolFailure.unavailable);
    }
  }
}
