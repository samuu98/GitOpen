import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:gitopen/application/watch/repo_change.dart';
import 'package:gitopen/application/watch/repo_watcher.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:gitopen/infrastructure/watch/working_tree_watch.dart';
import 'package:path/path.dart' as p;

/// [RepoWatcher] over `dart:io` [Directory.watch].
///
/// Watches the direct children of the git directory (HEAD, index, packed-refs,
/// the merge and rebase files), its `logs` and the whole `refs` tree — both of
/// the worktree's own git directory and, in a linked worktree, of the common
/// one that holds the shared refs. Each changed path is classified (see
/// [classifyGitChange]) and reported only when its content really differs, so
/// a file that git rewrites unchanged while the app reads never leads to
/// another refresh.
class IoRepoWatcher implements RepoWatcher {
  /// [recursive] tells whether one watch covers a whole tree. Linux has no
  /// such watch, so every folder under `refs` gets its own there. Elsewhere
  /// one watch on `refs` is needed: on Windows a watched folder cannot be
  /// replaced, and git deletes the empty ones.
  IoRepoWatcher({bool? recursive})
    : _recursive = recursive ?? !Platform.isLinux;

  final bool _recursive;

  @override
  Stream<RepoChange> changes(RepoLocation repo) {
    final controller = StreamController<RepoChange>();
    _GitDirWatch? watch;
    WorkingTreeWatch? tree;
    controller
      ..onListen = () {
        final gitDir = _resolveGitDir(repo.path);
        if (gitDir == null) {
          unawaited(controller.close());
          return;
        }
        watch = _GitDirWatch(
          {gitDir, _commonDir(gitDir)},
          controller,
          recursive: _recursive,
        )..start();
        if (!controller.isClosed) {
          tree = WorkingTreeWatch(repo.path, recursive: _recursive)
            ..start(() {
              if (!controller.isClosed) controller.add(RepoChange.workingTree);
            });
        }
      }
      ..onCancel = () async {
        await Future.wait([?watch?.stop(), ?tree?.stop()]);
      };
    return controller.stream;
  }

  /// `<repo>/.git` is a directory in a normal checkout, or a `gitdir: <path>`
  /// pointer file in linked worktrees/submodules.
  String? _resolveGitDir(String repoPath) {
    final dotGit = p.join(repoPath, '.git');
    if (Directory(dotGit).existsSync()) return p.normalize(dotGit);
    final f = File(dotGit);
    if (!f.existsSync()) return null;
    try {
      final line = f.readAsLinesSync().firstWhere(
        (l) => l.startsWith('gitdir:'),
        orElse: () => '',
      );
      if (line.isEmpty) return null;
      final target = line.substring('gitdir:'.length).trim();
      return p.normalize(p.join(repoPath, target));
    } on Object {
      return null;
    }
  }

  /// The directory with the shared refs: a linked worktree names it in its
  /// `commondir` file; otherwise it is [gitDir] itself.
  String _commonDir(String gitDir) {
    try {
      final target = File(p.join(gitDir, 'commondir')).readAsStringSync();
      return p.normalize(p.join(gitDir, target.trim()));
    } on FileSystemException {
      return gitDir;
    }
  }
}

/// The live watches behind one subscription.
class _GitDirWatch {
  _GitDirWatch(this._gitDirs, this._out, {required bool recursive})
    : _recursive = recursive;

  final Set<String> _gitDirs;
  final StreamController<RepoChange> _out;
  final bool _recursive;

  final _subs = <String, StreamSubscription<FileSystemEvent>>{};

  /// The last known content of every path seen so far.
  final _stamps = <String, String>{};
  final _changed = <String, RepoChange>{};
  final _failures = <String, int>{};

  /// How long a watch must last for its failures to be forgotten.
  static const _steady = Duration(minutes: 1);
  Timer? _batch;
  Future<void> _reported = Future.value();
  bool _stopped = false;

  void start() {
    for (final gitDir in _gitDirs) {
      _watch(gitDir, gitDir);
      _watch(p.join(gitDir, 'logs'), gitDir);
      _watchRefs(p.join(gitDir, 'refs'), gitDir);
    }
    if (_subs.isEmpty) {
      unawaited(_out.close());
      return;
    }
    _reported = _remember();
  }

  Future<void> stop() async {
    _stopped = true;
    _batch?.cancel();
    await Future.wait([for (final sub in _subs.values.toList()) sub.cancel()]);
  }

  /// Notes what the git directories hold now, to tell a later rewrite from a
  /// change. Refs are left out: there may be thousands.
  Future<void> _remember() async {
    for (final gitDir in _gitDirs) {
      final paths = [p.join(gitDir, 'logs', 'HEAD')];
      try {
        await for (final entry in Directory(gitDir).list()) {
          paths.add(entry.path);
        }
      } on FileSystemException {
        continue;
      }
      for (final path in paths) {
        if (classifyGitChange(p.relative(path, from: gitDir)) == null) continue;
        final stamp = _stampOf(path);
        // A change that arrived meanwhile is reported, not remembered: its
        // event may still be waiting.
        await Future<void>.delayed(Duration.zero);
        if (stamp != null && !_changed.containsKey(path)) _stamps[path] = stamp;
      }
    }
  }

  void _watch(String dir, String gitDir, {bool recursive = false}) {
    if (_stopped || _subs.containsKey(dir)) return;
    if (!Directory(dir).existsSync()) return;
    final steady = _failures.containsKey(dir)
        ? Timer(_steady, () => _failures.remove(dir))
        : null;
    _subs[dir] = Directory(dir)
        .watch(recursive: recursive)
        .listen(
          (event) => _onEvent(event, gitDir),
          onError: (Object e) {
            appLog.w('repo watcher error on $dir: $e');
            // Events may be lost, so everything may have changed.
            _emit(RepoChange.head);
          },
          onDone: () {
            _subs.remove(dir);
            steady?.cancel();
            if (_stopped) return;
            if (Directory(dir).existsSync()) {
              // Longer each time: a folder that can never be watched must not
              // keep the views refreshing.
              final failures = _failures[dir] = (_failures[dir] ?? 0) + 1;
              Timer(Duration(seconds: 1 << min(failures, 8)), () {
                _watch(dir, gitDir, recursive: recursive);
                // Nothing told what happened while nobody watched.
                if (_subs.containsKey(dir)) _emit(RepoChange.head);
              });
            } else if (_subs.isEmpty) {
              unawaited(_out.close());
            }
          },
        );
  }

  void _watchRefs(String dir, String gitDir) {
    if (_recursive) return _watch(dir, gitDir, recursive: true);
    if (!Directory(dir).existsSync()) return;
    _watch(dir, gitDir);
    try {
      for (final entry in Directory(dir).listSync()) {
        if (entry is Directory) _watchRefs(entry.path, gitDir);
      }
    } on FileSystemException {
      // Removed again meanwhile.
    }
  }

  void _onEvent(FileSystemEvent event, String gitDir) {
    // Git writes `x.lock` and renames it, so the file that matters is often
    // only the destination of a move.
    final destination = event is FileSystemMoveEvent ? event.destination : null;
    for (final path in [event.path, ?destination]) {
      _onPath(path, gitDir, maybeNew: event is! FileSystemModifyEvent);
    }
  }

  void _onPath(String path, String gitDir, {required bool maybeNew}) {
    final relative = p.relative(path, from: gitDir);
    final kind = classifyGitChange(relative);
    if (kind == null) return;
    if (maybeNew) _followFolder(path, relative, gitDir);
    _changed[path] = kind;
    _batch ??= Timer(const Duration(milliseconds: 50), () {
      _batch = null;
      _reported = _reported.then((_) => _report());
    });
  }

  /// Watches a folder that appeared after the start, or forgets one that went.
  void _followFolder(String path, String relative, String gitDir) {
    final inRefs = p.split(relative).first == 'refs';
    if (relative != 'logs' && !inRefs) return;
    if (!Directory(path).existsSync()) {
      unawaited(_subs.remove(path)?.cancel());
      return;
    }
    if (relative == 'logs') return _watch(path, gitDir);
    if (_recursive && relative != 'refs') return;
    // Refs written before the watch began have no event of their own.
    _stamps.remove(path);
    _watchRefs(path, gitDir);
  }

  /// Emits each kind of change once for the paths whose content differs.
  Future<void> _report() async {
    final batch = Map.of(_changed);
    _changed.clear();
    final emitted = <RepoChange>{};
    for (final MapEntry(key: path, value: kind) in batch.entries) {
      if (emitted.contains(kind)) {
        _stamps.remove(path);
        continue;
      }
      final stamp = _stampOf(path);
      if (stamp != null && stamp == _stamps[path]) continue;
      if (stamp == null) {
        _stamps.remove(path);
      } else {
        _stamps[path] = stamp;
      }
      emitted.add(kind);
      _emit(kind);
    }
  }

  void _emit(RepoChange change) {
    if (!_stopped && !_out.isClosed) _out.add(change);
  }

  /// Identifies the content at [path]; null when it cannot be read now.
  ///
  /// Opens and closes the file in one go: on Windows git cannot replace a file
  /// that is open here, and a rebase stops halfway when it is the index.
  static String? _stampOf(String path) {
    try {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.notFound) return 'absent';
      if (type == FileSystemEntityType.directory) return 'directory';
      final file = File(path);
      final isIndex = p.basename(path) == 'index';
      if (!isIndex && p.basename(p.dirname(path)) != 'logs') {
        return '${sha1.convert(file.readAsBytesSync())}';
      }
      // A log only grows and the index ends with its own checksum, so for
      // these large files the end tells enough.
      final open = file.openSync();
      final int length;
      final List<int> tail;
      try {
        length = open.lengthSync();
        open.setPositionSync(max(0, length - 20));
        tail = open.readSync(20);
      } finally {
        open.closeSync();
      }
      final unsigned = tail.every((byte) => byte == 0); // index.skipHash
      final date = unsigned ? file.statSync().modified : null;
      return '$length $tail $date';
    } on FileSystemException {
      return null;
    }
  }
}
