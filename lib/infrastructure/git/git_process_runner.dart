import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:path/path.dart' as p;

// The error classifier matches English diagnostics.
const _gitLocale = {'LC_ALL': 'C', 'LANG': 'C'};

// Nobody sees the terminal the app was started from, and on Windows it is a
// hidden one: git fails instead of waiting there, and ssh only opens a window.
const _noTerminalPrompt = {
  'GIT_TERMINAL_PROMPT': '0',
  'SSH_ASKPASS_REQUIRE': 'force',
};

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
    ..._noTerminalPrompt,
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
  /// The error text and the message are shown and logged, so neither keeps a
  /// credential that git or the user put in a URL.
  GitProcessException(this.args, this.exitCode, String stderr)
    : stderr = redactSecrets(_explainHostKey(_explainLock(stderr)));
  final List<String> args;
  final int exitCode;
  final String stderr;

  @override
  String toString() =>
      'git ${redactSecrets(args.join(' '))} failed ($exitCode): $stderr';
}

final _lockRefusal = RegExp(
  r"Unable to create '(.*[/\\]index\.lock)': File exists",
);
final _lockExplained = RegExp(r"the lock file '(.*[/\\]index\.lock)'");

/// Says which lock stopped a command and what to do, when that was the cause.
String _explainLock(String stderr) {
  final path = _lockRefusal.firstMatch(stderr)?[1];
  return path == null
      ? stderr
      : 'Another Git command is using this repository, or one that stopped '
            "left the lock file '$path' behind. Wait for the other command to "
            'finish. If no Git program is working here, delete that file and '
            'try again.';
}

/// Says how to accept an SSH server that ssh does not know yet. A key that
/// changed can be an attack, so there the warning of ssh stays.
String _explainHostKey(String stderr) =>
    stderr.contains('Host key verification failed') &&
        !stderr.contains('IDENTIFICATION HAS CHANGED')
    ? 'This computer has not accepted the key of the SSH server yet. Connect '
          'to it once in a terminal with ssh, check and accept its key, then '
          'try again.'
    : stderr;

/// A lock file as a stopped process left it.
typedef _LeftLock = ({DateTime modified, int size, String owner});

class GitProcessRunner {
  GitProcessRunner({this.executable = 'git'});
  final String executable;

  /// The environment the app itself runs in.
  Map<String, String> get hostEnvironment => Platform.environment;

  /// Locks left by the processes [stop] ended, by path.
  final Map<String, _LeftLock> _leftLocks = {};

  /// The processes that did not end yet.
  final Set<Process> _running = {};

  /// Ends [process] and everything it started, for a read: it holds no lock.
  /// Nothing is ended twice, or once its number can be of another program.
  Future<void> end(Process process) async {
    if (_running.remove(process)) await _killTree(process);
  }

  /// Ends [process] and everything it started, and waits for it. When the
  /// command ran with `core.lockfilePid`, remembers an index lock it held in
  /// the repository at [repoDir].
  Future<void> stop(Process process, {required String repoDir}) async {
    final pids = await _killTree(process);
    if (!Directory(repoDir).existsSync()) return;
    final result = await capture(repoDir, [
      'rev-parse',
      '--path-format=absolute',
      '--git-path',
      'index.lock',
    ]);
    if (result.exitCode != 0) return;
    final path = p.normalize((result.stdout as String).trim());
    final left = _lockAt(path);
    if (left != null && pids.contains(int.tryParse(left.owner))) {
      _leftLocks[path] = left;
    }
  }

  /// The lock that made a command fail with [message], when it is still the
  /// one a process ended by [stop] left.
  String? leftLock(String message) {
    final path = _lockExplained.firstMatch(message)?[1];
    if (path == null) return null;
    for (final MapEntry(key: known, value: left) in _leftLocks.entries) {
      if (p.equals(known, path) && _lockAt(known) == left) return known;
    }
    return null;
  }

  /// Deletes the lock at [path], unless it is not the one [leftLock] found.
  bool removeLeftLock(String path) {
    final left = _leftLocks.remove(path);
    if (left == null || _lockAt(path) != left) return false;
    File(path).deleteSync();
    File(_ownerFile(path)).deleteSync();
    return true;
  }

  String _ownerFile(String lock) => p.join(p.dirname(lock), 'index~pid.lock');

  _LeftLock? _lockAt(String path) {
    try {
      final stat = File(path).statSync();
      if (stat.type != FileSystemEntityType.file) return null;
      final owner = File(_ownerFile(path)).readAsStringSync();
      return (
        modified: stat.modified,
        size: stat.size,
        owner: owner.replaceFirst('pid ', '').trim(),
      );
    } on FileSystemException {
      return null;
    }
  }

  /// Returns the processes it ended. Killing only [process] would leave the
  /// ones that do the work: on Windows `git` itself is a launcher.
  Future<Set<int>> _killTree(Process process) async {
    if (Platform.isWindows) {
      var ended = '';
      try {
        final result = await Process.run(
          p.join(
            Platform.environment['SystemRoot'] ?? r'C:\Windows',
            'System32',
            'taskkill.exe',
          ),
          ['/PID', '${process.pid}', '/T', '/F'],
        );
        ended = '${result.stdout}';
      } on ProcessException catch (error) {
        appLog.w('git: could not end the process tree: ${error.message}');
      }
      process.kill();
      await process.exitCode;
      // It names each process it ended, in the language of the system.
      return {
        for (final match in RegExp(r'\d+').allMatches(ended))
          int.parse(match[0]!),
      };
    }
    final pids = _descendants(process.pid)..forEach(Process.killPid);
    process.kill();
    await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        for (final pid in pids) {
          Process.killPid(pid, ProcessSignal.sigkill);
        }
        return process.exitCode;
      },
    );
    return pids;
  }

  /// The entries of `/proc`, where there is one. The whole listing fails when
  /// any process of the computer ends during it, so it is asked again.
  List<FileSystemEntity> _processFolders() {
    final proc = Directory('/proc');
    if (!proc.existsSync()) return const [];
    for (var tries = 0; tries < 20; tries++) {
      try {
        return proc.listSync(followLinks: false);
      } on FileSystemException {
        continue;
      }
    }
    return const [];
  }

  /// [root] and the processes below it, from the parent in `/proc/<pid>/stat`.
  Set<int> _descendants(int root) {
    final parents = <int, int>{};
    for (final entry in _processFolders()) {
      final pid = int.tryParse(p.basename(entry.path));
      if (pid == null) continue;
      try {
        final stat = File(p.join(entry.path, 'stat')).readAsStringSync();
        // The name in parentheses can hold anything; the state and the
        // parent follow it.
        final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
        parents[pid] = int.parse(fields[1]);
      } on FileSystemException {
        continue; // It ended in the meantime.
      }
    }
    final found = {root};
    for (var before = 0; before != found.length;) {
      before = found.length;
      for (final MapEntry(key: pid, value: parent) in parents.entries) {
        if (found.contains(parent)) found.add(pid);
      }
    }
    return found;
  }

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
    final ended = ActionRecord.current?.started(args, workingDir);
    // With it git writes what it thinks of a signature before the commit, also
    // in a format of the app. No command on record or in an error has this.
    final all = ['-c', 'log.showSignature=false', ...args];
    try {
      final process = startProcess != null
          ? await startProcess(executable, all, workingDir, env)
          : await Process.start(
              executable,
              all,
              workingDirectory: workingDir,
              environment: env,
              includeParentEnvironment: false,
            );
      _running.add(process);
      unawaited(
        process.exitCode.whenComplete(() => _running.remove(process)),
      );
      if (ended != null) unawaited(process.exitCode.then(ended));
      return process;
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
  /// child outlives it, its process tree is ended and a timeout
  /// [GitProcessException] (exit `-1`) is thrown, so a hung git can never wedge
  /// the caller. Uses `Process.start` (not `Process.run`) so the child can be
  /// killed; stdout/stderr are drained concurrently to avoid a pipe deadlock on
  /// large output. The tree is also ended when [cancel] completes.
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
    if (input?.isNotEmpty ?? false) ActionRecord.current?.gaveInput(args);
    unawaited(cancel?.then((_) => end(proc)));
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
      unawaited(end(proc));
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
  Future<Uint8List> runBytes(String workingDir, List<String> args) =>
      runWithInputBytes(workingDir, args, null);

  /// [runBytes] for a command that reads [input].
  Future<Uint8List> runWithInputBytes(
    String workingDir,
    List<String> args,
    List<int>? input,
  ) async {
    final proc = await start(workingDir, args);
    final builder = BytesBuilder(copy: false);
    final (_, err, exitCode, _) = await (
      proc.stdout.forEach(builder.add),
      proc.stderr.transform(gitOutputDecoder).join(),
      proc.exitCode,
      input == null ? Future<IOException?>.value() : writeGitInput(proc, input),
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
