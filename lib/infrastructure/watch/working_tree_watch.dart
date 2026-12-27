import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

/// One root handle on Windows so git can move any child. Linux needs a
/// watch per directory. An unavailable watch leaves focus refresh in place.
final class WorkingTreeWatch {
  WorkingTreeWatch(this.root, {required this.recursive});

  final String root;
  final bool recursive;
  final _subs = <String, StreamSubscription<FileSystemEvent>>{};
  final _paths = <String>{};

  /// Folders git ignores whole: a watch in each would use up the few that
  /// Linux gives to all the programs of a person.
  final _ignored = <String>{};
  Timer? _batch;
  bool _stopped = false;
  late final void Function() _changed;

  void start(void Function() changed) {
    if (!FileSystemEntity.isWatchSupported) return;
    _changed = changed;
    unawaited(_start());
  }

  Future<void> _start() async {
    if (!recursive) {
      try {
        final result = await GitProcessRunner().capture(root, const [
          'ls-files',
          '--others',
          '--ignored',
          '--exclude-standard',
          '--directory',
          '-z',
        ]);
        for (final path in (result.stdout as String).split('\x00')) {
          if (path.endsWith('/')) _ignored.add(p.normalize(p.join(root, path)));
        }
      } on Exception {
        // The watch below finds out by itself that the folder is gone.
      }
    }
    await _attach(Directory(root));
  }

  Future<void> stop() async {
    _stopped = true;
    _batch?.cancel();
    final subs = _subs.values.toList();
    _subs.clear();
    await Future.wait(subs.map((sub) => sub.cancel()));
  }

  Future<void> _attach(Directory dir) async {
    if (_stopped || _subs.containsKey(dir.path)) return;
    try {
      _subs[dir.path] = dir
          .watch(recursive: recursive)
          .listen(
            _onEvent,
            onError: (Object _) => unawaited(stop()),
            onDone: () => _subs.remove(dir.path),
          );
      if (recursive) return;
      await for (final entry in dir.list(followLinks: false)) {
        if (_stopped) return;
        if (entry is Directory &&
            p.basename(entry.path) != '.git' &&
            !_ignored.contains(p.normalize(entry.path))) {
          await _attach(entry);
        }
      }
    } on FileSystemException {
      // The directory disappeared or cannot be watched.
    }
  }

  void _onEvent(FileSystemEvent event) {
    if (_stopped || (event.isDirectory && event is FileSystemModifyEvent)) {
      return;
    }
    final to = event is FileSystemMoveEvent ? event.destination : null;
    for (final path in [event.path, ?to]) {
      final parts = p.split(p.relative(path, from: root));
      if (parts.any((part) => p.equals(part, '.git') || part == '..')) {
        continue;
      }
      if (!recursive && event is! FileSystemModifyEvent) {
        if (!FileSystemEntity.isDirectorySync(path)) {
          final gone = _subs.keys.where(
            (dir) => dir == path || p.isWithin(path, dir),
          );
          for (final dir in gone.toList()) {
            unawaited(_subs.remove(dir)?.cancel());
          }
        }
      }
      _paths.add(parts.join('/'));
      _batch ??= Timer(const Duration(milliseconds: 100), _report);
    }
  }

  Future<void> _report() async {
    final paths = _paths.toSet();
    _paths.clear();
    try {
      // Git knows nested, global and negated rules and tracked exceptions.
      final result = await GitProcessRunner().capture(
        root,
        ['check-ignore', '--stdin', '-z'],
        input: utf8.encode('${paths.join('\x00')}\x00'),
      );
      if (_stopped) return;
      paths.removeAll((result.stdout as String).split('\x00'));
      if (paths.isEmpty) return;
      if (!recursive) {
        for (final path in paths) {
          final full = p.join(root, path);
          if (FileSystemEntity.typeSync(full, followLinks: false) ==
              FileSystemEntityType.directory) {
            await _attach(Directory(full));
          }
        }
      }
      if (!_stopped) _changed();
    } on Exception {
      // A repository can go away while Git starts.
    } finally {
      // A build writes without a pause: git is asked once a second then.
      _batch = _stopped
          ? null
          : Timer(const Duration(seconds: 1), () {
              _batch = null;
              if (_paths.isNotEmpty) unawaited(_report());
            });
    }
  }
}
