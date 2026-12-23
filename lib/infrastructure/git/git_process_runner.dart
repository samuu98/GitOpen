import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';

// The error classifier matches English diagnostics.
const _gitLocale = {'LC_ALL': 'C', 'LANG': 'C'};

// From git rev-parse --local-env-vars, plus editor and pathspec overrides
// that must not leak from the shell that launched the app.
const _unsetGitEnvironment = {
  'GIT_ALTERNATE_OBJECT_DIRECTORIES',
  'GIT_COMMON_DIR',
  'GIT_CONFIG',
  'GIT_CONFIG_COUNT',
  'GIT_CONFIG_PARAMETERS',
  'GIT_DIR',
  'GIT_EDITOR',
  'GIT_GRAFT_FILE',
  'GIT_GLOB_PATHSPECS',
  'GIT_ICASE_PATHSPECS',
  'GIT_IMPLICIT_WORK_TREE',
  'GIT_INDEX_FILE',
  'GIT_LITERAL_PATHSPECS',
  'GIT_NOGLOB_PATHSPECS',
  'GIT_NO_REPLACE_OBJECTS',
  'GIT_OBJECT_DIRECTORY',
  'GIT_PREFIX',
  'GIT_REPLACE_REF_BASE',
  'GIT_SEQUENCE_EDITOR',
  'GIT_SHALLOW_FILE',
  'GIT_WORK_TREE',
};

/// Preserves the host environment except for Git's repository and UI
/// overrides. Explicit values can still select a temporary index or editor.
Map<String, String> buildGitEnvironment([
  Map<String, String> extra = const {},
]) {
  String key(String name) => Platform.isWindows ? name.toUpperCase() : name;

  return {
    for (final entry in Platform.environment.entries)
      if (!_unsetGitEnvironment.contains(key(entry.key)))
        key(entry.key): entry.value,
    ..._gitLocale,
    'GIT_EDITOR': 'true',
    for (final entry in extra.entries) key(entry.key): entry.value,
  };
}

/// Decode a complete pipe with one decoder, including split UTF-8 sequences.
const gitOutputDecoder = Utf8Decoder(allowMalformed: true);

typedef GitProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> args,
      String workingDirectory,
      Map<String, String> environment,
    );

final class GitProcessException implements Exception {
  GitProcessException(this.args, this.exitCode, this.stderr);
  final List<String> args;
  final int exitCode;
  final String stderr;

  /// Args with any `http.[<url>.]extraheader=Authorization: Basic …` value
  /// redacted, so the exception message (and any logs derived from it) never
  /// leaks the in-app credential.
  List<String> get _safeArgs =>
      args.map(redactExtraheaderArg).toList(growable: false);

  @override
  String toString() => 'git ${_safeArgs.join(' ')} failed ($exitCode): $stderr';
}

class GitProcessRunner {
  GitProcessRunner({this.executable = 'git'});
  final String executable;

  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) async {
    if (workingDir.contains('\x00') ||
        args.any((arg) => arg.contains('\x00'))) {
      throw GitProcessException(args, -1, 'Git arguments contain a NUL byte.');
    }
    final env = buildGitEnvironment(environment);
    try {
      if (startProcess != null) {
        return await startProcess(executable, args, workingDir, env);
      }
      return await Process.start(
        executable,
        args,
        workingDirectory: workingDir,
        environment: env,
        includeParentEnvironment: false,
      );
    } on ProcessException catch (error) {
      throw GitProcessException(
        args,
        -1,
        'Could not start Git in $workingDir: ${error.message}',
      );
    }
  }

  /// Runs `git args` in [workingDir] and returns stdout, throwing a
  /// [GitProcessException] on a non-zero exit. When [timeout] is given and the
  /// child outlives it, the process is killed and a timeout
  /// [GitProcessException] (exit `-1`) is thrown, so a hung git can never wedge
  /// the caller. Uses `Process.start` (not `Process.run`) so the child can be
  /// killed; stdout/stderr are drained concurrently to avoid a pipe deadlock on
  /// large output. The child is also killed when [cancel] completes.
  Future<String> run(
    String workingDir,
    List<String> args, {
    Duration? timeout,
    Future<void>? cancel,
  }) async {
    final tag = args.take(3).join(' ');
    final sw = Stopwatch()..start();
    appLog.d('git[$tag] start');
    final result = await capture(
      workingDir,
      args,
      timeout: timeout,
      cancel: cancel,
      input: null,
    );
    final out = result.stdout as String;
    appLog.d(
      'git[$tag] done in ${sw.elapsedMilliseconds}ms '
      '(exit=${result.exitCode}, stdout=${out.length}B)',
    );
    if (result.exitCode != 0) {
      throw GitProcessException(args, result.exitCode, result.stderr as String);
    }
    return out;
  }

  /// Collects both pipes, including on a non-zero Git exit.
  Future<ProcessResult> capture(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    Duration? timeout,
    Future<void>? cancel,
    List<int>? input = const [],
  }) async {
    final proc = await start(workingDir, args, environment: environment);
    unawaited(cancel?.then((_) => proc.kill()));
    final pipes = (
      proc.stdout.transform(gitOutputDecoder).join(),
      proc.stderr.transform(gitOutputDecoder).join(),
      proc.exitCode,
      input == null ? Future<IOException?>.value() : writeGitInput(proc, input),
    ).wait;
    try {
      final (out, err, exit, inputError) = await (timeout == null
          ? pipes
          : pipes.timeout(timeout));
      if (exit == 0 && inputError != null) {
        throw GitProcessException(
          args,
          -1,
          'Could not send Git input: $inputError',
        );
      }
      return ProcessResult(proc.pid, exit, out, err);
    } on TimeoutException {
      proc.kill();
      throw GitProcessException(
        args,
        -1,
        'git ${args.take(3).join(' ')} timed out after '
        '${timeout!.inMilliseconds}ms',
      );
    }
  }

  /// Like [run] but returns raw stdout bytes (no UTF-8 decode) — blob
  /// content such as images would be corrupted by text decoding.
  Future<Uint8List> runBytes(String workingDir, List<String> args) async {
    final proc = await start(workingDir, args);
    final builder = BytesBuilder(copy: false);
    final (_, err, exitCode) = await (
      proc.stdout.forEach(builder.add),
      proc.stderr.transform(gitOutputDecoder).join(),
      proc.exitCode,
    ).wait;
    if (exitCode != 0) throw GitProcessException(args, exitCode, err);
    return builder.takeBytes();
  }

  Future<String> runWithStdin(
    String workingDir,
    List<String> args,
    String input,
  ) => runWithInput(workingDir, args, utf8.encode(input));

  Future<String> runWithInput(
    String workingDir,
    List<String> args,
    List<int> input, {
    Map<String, String> environment = const {},
  }) async {
    final result = await capture(
      workingDir,
      args,
      input: input,
      environment: environment,
    );
    if (result.exitCode != 0) {
      throw GitProcessException(args, result.exitCode, result.stderr as String);
    }
    return result.stdout as String;
  }
}

/// Writes stdin while stdout and stderr are being drained. A Git diagnostic
/// takes precedence over a broken pipe when the child rejects its arguments.
Future<IOException?> writeGitInput(Process process, List<int> input) async {
  try {
    await Future.wait<void>([
      process.stdin.done.then<void>((_) {}),
      Future<void>.sync(() async {
        process.stdin.add(input);
        await process.stdin.close();
      }),
    ]);
    return null;
  } on IOException catch (error) {
    return error;
  }
}
