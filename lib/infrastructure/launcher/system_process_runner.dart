import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gitopen/application/launcher/process_runner.dart';
import 'package:path/path.dart' as p;

class SystemProcessRunner implements ProcessRunner {
  SystemProcessRunner({this.earlyExit = const Duration(seconds: 3)});

  /// How long a started shim may take to report a failure.
  final Duration earlyExit;

  @override
  Future<ProcessProbeResult> probe(String command) async {
    try {
      // `where` answers in the console code page; without UTF-8 an accented
      // folder comes back as a path that does not exist.
      final result = Platform.isWindows
          ? await Process.run(
              'cmd.exe',
              ['/d', '/s', '/v:off', '/c', 'chcp 65001>nul&%GITOPEN_LINE%'],
              environment: {'GITOPEN_LINE': 'where ${_quoted(command)}'},
              stdoutEncoding: const Utf8Codec(allowMalformed: true),
            )
          : await Process.run('which', [command]);
      if (result.exitCode != 0) return const ProcessProbeResult(false, null);
      final found = const LineSplitter()
          .convert(result.stdout as String)
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty);
      final path = Platform.isWindows ? _runnable(found) : found.firstOrNull;
      return ProcessProbeResult(path != null, path);
    } on ProcessException {
      return const ProcessProbeResult(false, null);
    }
  }

  static const _extensions = ['.exe', '.cmd', '.bat'];

  /// `where code` lists the extensionless Unix script first: only an
  /// executable or a batch shim can be started.
  static String? _runnable(Iterable<String> found) {
    for (final extension in _extensions) {
      for (final path in found) {
        if (path.toLowerCase().endsWith(extension)) return path;
      }
    }
    return null;
  }

  @override
  Future<bool> startDetached(
    String executable,
    List<String> args, {
    String? workingDirectory,
    bool console = false,
  }) async {
    try {
      if (!Platform.isWindows) {
        // Output goes to /dev/null, so the child outlives GitOpen.
        return await _startedWell(
          await Process.start('sh', [
            '-c',
            r'exec "$@" </dev/null >/dev/null 2>&1',
            'sh',
            executable,
            ...args,
          ], workingDirectory: workingDirectory),
        );
      }
      final program = await _withExtension(executable);
      final extension = p.extension(program).toLowerCase();
      if (extension == '.cmd' || extension == '.bat') {
        return await _runLine(
          [_quoted(program), ...args.map(_quoted), '>nul 2>&1 <nul'],
          workingDirectory,
        );
      }
      if (console || _isConsoleProgram(program)) {
        // A detached console program gets no window; `start` opens one.
        return await _runLine([
          'start ""',
          if (workingDirectory != null) '/D ${_quoted(workingDirectory)}',
          _quoted(program),
          ...args.map(_quoted),
        ], null);
      }
      await Process.start(
        program,
        args,
        workingDirectory: workingDirectory,
        mode: ProcessStartMode.detached,
      );
      return true;
    } on ProcessException {
      return false;
    }
  }

  /// Completes a name such as `code` the way a Windows shell does.
  Future<String> _withExtension(String executable) async {
    if (p.extension(executable).isNotEmpty) return executable;
    final resolved = p.isAbsolute(executable)
        ? _runnable([
            for (final extension in _extensions)
              if (File('$executable$extension').existsSync())
                '$executable$extension',
          ])
        : (await probe(executable)).resolvedPath;
    return resolved ?? executable;
  }

  /// Runs a command line through cmd. The line travels in an environment
  /// variable: Dart cannot pass inner quotes to cmd in an argument, and cmd
  /// expands the variable once, so `%`, `&`, `^` and `!` inside the quotes
  /// stay plain characters.
  Future<bool> _runLine(List<String> parts, String? workingDirectory) async =>
      _startedWell(
        await Process.start(
          'cmd.exe',
          ['/d', '/s', '/v:off', '/c', '%GITOPEN_LINE%'],
          workingDirectory: workingDirectory,
          environment: {'GITOPEN_LINE': parts.join(' ')},
        ),
      );

  /// A detached process has no exit code in Dart, so the child is started
  /// normally and given a moment to fail.
  Future<bool> _startedWell(Process process) async {
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final code = await process.exitCode.timeout(earlyExit, onTimeout: () => 0);
    return code == 0;
  }

  static final _plain = RegExp(r'^[\w./-]+$');

  static String _quoted(String value) {
    // cmd does not recognize its own switches (`/K`) inside quotes.
    if (_plain.hasMatch(value)) return value;
    if (value.contains('"')) {
      throw ProcessException(value, const [], 'Quotes are not allowed');
    }
    // A final backslash would escape the closing quote (`C:\`).
    return value.endsWith(r'\') ? '"$value\\"' : '"$value"';
  }

  /// Whether the PE header of [program] asks for a console (vim, helix).
  static bool _isConsoleProgram(String program) {
    try {
      final file = File(program).openSync();
      try {
        final header = file.readSync(4096).buffer.asByteData();
        if (header.lengthInBytes < 0x40) return false;
        final subsystem = header.getUint32(0x3c, Endian.little) + 0x5c;
        return subsystem + 2 <= header.lengthInBytes &&
            header.getUint16(subsystem, Endian.little) == 3;
      } finally {
        file.closeSync();
      }
    } on FileSystemException {
      return false;
    }
  }
}
