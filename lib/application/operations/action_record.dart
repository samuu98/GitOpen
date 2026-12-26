import 'dart:async';

import 'package:gitopen/application/git/git_command.dart';

/// What one action of the user did: the git commands it ran and the restore
/// point it took. Everything started inside [record] writes to it.
final class ActionRecord {
  /// The record of the action this code runs for, or null outside of one.
  static ActionRecord? get current =>
      Zone.current[ActionRecord] as ActionRecord?;

  /// Runs [body] for the app itself: its commands are not of the action.
  static T unrecorded<T>(T Function() body) =>
      runZoned(body, zoneValues: {ActionRecord: null});

  static const _most = 200;

  final _commands = <GitCommand>[];
  final _started = Map<List<String>, int>.identity();

  /// The first ones, in the order they started.
  List<GitCommand> get commands => List.unmodifiable(_commands);

  /// The action in the words of its restore point.
  String? action;

  /// The restore point that undoes the action, once it is known that the
  /// action changed something.
  String? point;

  /// The progress record the action started last.
  String? operationId;

  var _ended = false;

  /// Runs [action] and records it. What it leaves running is not recorded.
  Future<T> record<T>(Future<T> Function() action) async {
    try {
      return await within(action);
    } finally {
      _ended = true;
    }
  }

  /// Runs a part of the action that is on record again, inside [unrecorded].
  T within<T>(T Function() body) =>
      runZoned(body, zoneValues: {ActionRecord: this});

  /// Notes a command that starts; the result is called when it ends.
  void Function(int exitCode) started(
    List<String> arguments,
    String folder,
  ) {
    if (_ended || _commands.length == _most) return (_) {};
    final index = _commands.length;
    final clock = Stopwatch()..start();
    _commands.add(GitCommand(arguments, folder: folder));
    _started[arguments] = index;
    return (exitCode) =>
        _commands[index] = _commands[index].ended(exitCode, clock.elapsed);
  }

  /// Notes that the command started with this very list got standard input.
  void gaveInput(List<String> arguments) {
    if (_started[arguments] case final index?) {
      _commands[index] = _commands[index].withInput();
    }
  }
}
