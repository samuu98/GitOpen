import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

/// A git that never ends. As on Windows, what is started is only a launcher,
/// and the process behind it does the work: that one says [says] and waits.
final class StuckGit {
  StuckGit._(this._folder, this._server, this.says) {
    _server.listen((socket) {
      final gone = Completer<void>();
      _sockets.add(socket);
      _gone.add(gone.future);
      void end([Object? _]) => gone.isCompleted ? null : gone.complete();
      socket
        ..listen((_) {}, onDone: end, onError: end)
        ..write('HTTP/1.0 200 OK\r\n\r\n')
        ..add(utf8.encode(says))
        ..done.ignore();
      if (!_working.isCompleted) _working.complete();
    });
  }

  static Future<StuckGit> create({String says = ''}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final folder = await Directory.systemTemp.createTemp('stuck_git_');
    final git = StuckGit._(folder, server, says);
    final work = 'curl -q -sN --noproxy "*" http://127.0.0.1:${server.port}/';
    final script = File(git._script);
    if (Platform.isWindows) {
      await script.writeAsString('@$work\r\n');
    } else {
      await script.writeAsString('#!/bin/sh\n$work\nexit 0\n');
      await Process.run('chmod', ['+x', script.path]);
    }
    return git;
  }

  final Directory _folder;
  final ServerSocket _server;
  final String says;
  final _sockets = <Socket>[];
  final _gone = <Future<void>>[];
  final _working = Completer<void>();

  String get _script =>
      p.join(_folder.path, Platform.isWindows ? 'git.cmd' : 'git');

  GitProcessRunner get runner => GitProcessRunner(executable: _script);

  /// The real git, stuck only in the commands [isStuck] says.
  GitProcessRunner only(bool Function(List<String> args) isStuck) =>
      _PartlyStuck(runner, isStuck);

  /// How many times it was asked something.
  int get runs => _gone.length;

  /// Completes when the first process behind a launcher is at work.
  Future<void> get working => _working.future;

  /// Completes when no process behind a launcher is left.
  Future<void> get gone async {
    await working;
    await Future.wait(_gone).timeout(const Duration(seconds: 20));
  }

  /// Runs [body] with the limits of a second and more over once git is at work
  /// and what it says had the time to arrive, however slow the machine is.
  T hurried<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, duration, callback) {
        if (duration < const Duration(seconds: 1)) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = parent.createTimer(zone, duration * 20, callback);
        unawaited(
          working.then(
            (_) => parent.createTimer(zone, const Duration(seconds: 1), () {
              if (!timer.isActive) return;
              timer.cancel();
              callback();
            }),
          ),
        );
        return timer;
      },
    ),
  );

  Future<void> dispose() async {
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
    await _folder.delete(recursive: true);
  }
}

final class _PartlyStuck extends GitProcessRunner {
  _PartlyStuck(this._stuck, this._isStuck);
  final GitProcessRunner _stuck;
  final bool Function(List<String> args) _isStuck;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) => super.start(
    workingDir,
    args,
    environment: environment,
    startProcess: _isStuck(args)
        ? (_, args, dir, env) => _stuck.start(dir, args, environment: env)
        : startProcess,
  );
}
