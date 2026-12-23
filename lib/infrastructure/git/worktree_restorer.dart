import 'dart:convert';
import 'dart:io';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

/// Git's own lock on the index of one worktree, so no other git command
/// changes it during a restore.
final class IndexLock {
  IndexLock._(this._gitDir);

  factory IndexLock.acquire(String gitDir) {
    try {
      File(p.join(gitDir, 'index.lock')).createSync(exclusive: true);
    } on FileSystemException {
      throw GitProcessException(
        ['update-index'],
        -1,
        'Another Git command is using this repository (index.lock).',
      );
    }
    return IndexLock._(gitDir);
  }

  final String _gitDir;
  bool _held = true;

  String get _index => p.join(_gitDir, 'index');

  /// Replaces the index with [file] and releases the lock.
  Future<void> install(File file) async {
    final lock = await file.rename(p.join(_gitDir, 'index.lock'));
    await lock.rename(_index);
    _held = false;
  }

  void release() {
    if (_held) File(p.join(_gitDir, 'index.lock')).deleteSync();
    _held = false;
  }
}

bool _holdsFile(String state) => [
  SavedFile.file,
  SavedFile.executable,
  SavedFile.link,
  SavedFile.clean,
].contains(state.split(' ').first);

bool _isEmpty(String state) =>
    state == SavedFile.absent || state == SavedFile.folder;

/// Writes a saved [WorktreeSnapshot] back, touching only its paths.
final class WorktreeRestorer {
  const WorktreeRestorer(this._runner, this._store);
  final GitProcessRunner _runner;
  final RestorePointStore _store;

  /// Files outside [files] that stand where one of them must be written.
  List<String> blockers(String dir, Map<String, String> files) {
    final result = <String>{};
    final folded = {for (final path in files.keys) path.toLowerCase(): path};
    bool isEmpty(String path) =>
        _isEmpty(files[path] ?? files[otherCase(dir, path, folded)] ?? '');
    for (final MapEntry(key: path, value: state) in files.entries) {
      if (!_holdsFile(state)) continue;
      for (
        var parent = p.posix.dirname(path);
        parent != '.';
        parent = p.posix.dirname(parent)
      ) {
        final type = _type(dir, parent);
        if ((type == FileSystemEntityType.file ||
                type == FileSystemEntityType.link) &&
            !isEmpty(parent)) {
          result.add(parent);
        }
      }
      if (_type(dir, path) != FileSystemEntityType.directory) continue;
      for (final entity in Directory(
        p.join(dir, path),
      ).listSync(recursive: true, followLinks: false)) {
        if (entity is Directory) continue;
        final inside = p.posix.joinAll(
          p.split(p.relative(entity.path, from: dir)),
        );
        if (!isEmpty(inside)) result.add(inside);
      }
    }
    return result.toList()..sort();
  }

  FileSystemEntityType _type(String dir, String path) =>
      FileSystemEntity.typeSync(p.join(dir, path), followLinks: false);

  Future<void> files(String dir, Map<String, String> files) async {
    for (final MapEntry(key: path, value: state) in files.entries) {
      if (_isEmpty(state)) await _remove(dir, path);
    }
    final temporary = await _store.temporary();
    try {
      final contents = <(String, bool), List<String>>{};
      for (final MapEntry(key: path, value: state) in files.entries) {
        final [kind, ...rest] = state.split(' ');
        if (kind == SavedFile.file || kind == SavedFile.executable) {
          final key = (rest.single, kind == SavedFile.executable);
          contents.putIfAbsent(key, () => []).add(path);
        }
      }
      final extracted = await _store.extract(
        contents.keys.toSet(),
        temporary,
      );
      // Git reads the attributes on disk to write the clean files.
      bool attributes(String path) =>
          p.posix.basename(path) == '.gitattributes';
      for (final first in [true, false]) {
        for (final MapEntry(:key, value: paths) in contents.entries) {
          for (final path in paths.where((p) => attributes(p) == first)) {
            await _makeRoom(dir, path);
            await File(extracted[key]!).copy(p.join(dir, path));
          }
        }
        final clean = {
          for (final MapEntry(key: path, value: state) in files.entries)
            if (state.startsWith('${SavedFile.clean} ') &&
                attributes(path) == first)
              path: state.substring(SavedFile.clean.length + 1),
        };
        await _checkout(dir, clean, p.join(temporary.path, 'clean-$first'));
      }
      for (final MapEntry(key: path, value: state) in files.entries) {
        if (!state.startsWith('${SavedFile.link} ')) continue;
        await _makeRoom(dir, path);
        await Link(
          p.join(dir, path),
        ).create(state.substring(SavedFile.link.length + 1));
      }
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  /// Deletes the file at [path] and the folders this leaves empty.
  Future<void> _remove(String dir, String path) async {
    final full = p.join(dir, path);
    final type = _type(dir, path);
    if (type == FileSystemEntityType.file) {
      await File(full).delete();
    } else if (type == FileSystemEntityType.link) {
      await Link(full).delete();
    } else {
      return;
    }
    for (
      var parent = p.dirname(full);
      p.isWithin(dir, parent) && Directory(parent).listSync().isEmpty;
      parent = p.dirname(parent)
    ) {
      await Directory(parent).delete();
    }
  }

  Future<void> _makeRoom(String dir, String path) async {
    final full = p.join(dir, path);
    final type = _type(dir, path);
    if (type == FileSystemEntityType.file) {
      await File(full).delete();
    } else if (type == FileSystemEntityType.link) {
      await Link(full).delete();
    } else if (type == FileSystemEntityType.directory) {
      // [blockers] found no file in it.
      await Directory(full).delete(recursive: true);
    } else {
      await Directory(p.dirname(full)).create(recursive: true);
    }
  }

  /// Lets git write [clean], `<mode> <blob>` by path, with its own filters.
  Future<void> _checkout(
    String dir,
    Map<String, String> clean,
    String index,
  ) async {
    if (clean.isEmpty) return;
    for (final path in clean.keys) {
      await _makeRoom(dir, path);
    }
    final environment = {'GIT_INDEX_FILE': index};
    await _runner.runWithInput(
      dir,
      ['update-index', '-z', '--index-info'],
      utf8.encode(
        [
          for (final MapEntry(key: path, value: entry) in clean.entries)
            '$entry 0\t$path\x00',
        ].join(),
      ),
      environment: environment,
    );
    await _runner.runWithInput(
      dir,
      ['checkout-index', '-q', '-a', '-f'],
      const [],
      environment: environment,
    );
  }

  /// Puts back the saved entries of [index] and keeps every other one. The
  /// files must already be there, for `git add -N`.
  Future<void> index(
    String dir,
    String gitDir,
    Map<String, String> index,
    IndexLock lock,
  ) async {
    if (index.isEmpty) return;
    // In the git folder, where a split index finds its shared part.
    final work = File(p.join(gitDir, 'gitopen-index'));
    if (work.existsSync()) await work.delete();
    final current = File(p.join(gitDir, 'index'));
    if (current.existsSync()) await current.copy(work.path);
    final environment = {'GIT_INDEX_FILE': work.path};
    Future<void> run(List<String> args, Iterable<String> records) async {
      if (records.isEmpty) return;
      await _runner.runWithInput(
        dir,
        args,
        utf8.encode(records.map((record) => '$record\x00').join()),
        environment: environment,
      );
    }

    List<String> entries(String lines) => [
      for (final line in const LineSplitter().convert(lines))
        if (line.contains(' ')) line,
    ];
    final intended = {
      for (final MapEntry(key: path, value: lines) in index.entries)
        if (lines.contains(intentToAddFlag)) path,
    };
    await run(['update-index', '-z', '--force-remove', '--stdin'], index.keys);
    await run(
      ['update-index', '-z', '--index-info'],
      [
        for (final MapEntry(key: path, value: lines) in index.entries)
          if (!intended.contains(path))
            for (final entry in entries(lines)) '$entry\t$path',
      ],
    );
    await run(
      [
        '--literal-pathspecs',
        'add',
        '--intent-to-add',
        '--force',
        '--pathspec-from-file=-',
        '--pathspec-file-nul',
      ],
      intended.where((path) => _type(dir, path) == FileSystemEntityType.file),
    );
    await run(
      ['update-index', '-z', '--skip-worktree', '--stdin'],
      [
        for (final MapEntry(key: path, value: lines) in index.entries)
          if (lines.contains(skipWorktreeFlag)) path,
      ],
    );
    // Exits 1 when a file differs, which is what the saved state can be.
    await _runner.capture(
      dir,
      ['update-index', '-q', '--unmerged', '--refresh'],
      environment: environment,
    );
    await lock.install(work);
  }

  /// Writes the files of a merge, cherry-pick or revert under way.
  Future<void> operation(String gitDir, Map<String, String> operation) async {
    for (final name in operationFiles) {
      final file = File(p.join(gitDir, name));
      if (operation[name] case final content?) {
        await file.writeAsBytes(base64Decode(content), flush: true);
      } else if (file.existsSync()) {
        await file.delete();
      }
    }
  }
}
