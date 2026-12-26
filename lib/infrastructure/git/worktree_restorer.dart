import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/junction.dart';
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

/// Where the junction in [state] leads, or null when it is not one.
String? _junction(String state) => state.startsWith('${SavedFile.junction} ')
    ? state.substring(SavedFile.junction.length + 1)
    : null;

bool _isEmpty(String state) =>
    state == SavedFile.absent || state == SavedFile.folder;

/// Writes a saved [WorktreeSnapshot] back, touching only its paths.
final class WorktreeRestorer {
  const WorktreeRestorer(this._runner, this._store);
  final GitProcessRunner _runner;
  final RestorePointStore _store;

  /// Files outside [files] that stand where one of them must be written, also
  /// behind a junction that has to be made again.
  Future<List<String>> blockers(String dir, Map<String, String> files) async {
    final result = <String>{};
    final folded = {for (final path in files.keys) path.toLowerCase(): path};
    String? saved(String path) =>
        files[path] ?? files[otherCase(dir, path, folded)];
    // Such a link takes the place of the paths behind it.
    bool givesWay(String path, String state) =>
        saved(path) != null &&
        (_isEmpty(saved(path)!) ||
            _junction(state) != null ||
            state.startsWith('${SavedFile.link} '));
    for (final MapEntry(key: path, value: state) in files.entries) {
      final junction = _junction(state);
      if (junction == null && !_holdsFile(state)) continue;
      if (junction != null) {
        if (_isJunctionTo(dir, path, junction)) continue;
        result.addAll(await _changedBehind(path, junction, files));
      }
      for (
        var parent = p.posix.dirname(path);
        parent != '.';
        parent = p.posix.dirname(parent)
      ) {
        final type = _type(dir, parent);
        if ((type == FileSystemEntityType.file ||
                type == FileSystemEntityType.link) &&
            !_isEmpty(saved(parent) ?? '') &&
            _junction(saved(parent) ?? '') == null) {
          result.add(parent);
        }
      }
      if (gitType(p.join(dir, path)) != FileSystemEntityType.directory) {
        continue;
      }
      for (final entity in Directory(
        p.join(dir, path),
      ).listSync(recursive: true, followLinks: false)) {
        if (entity is Directory) continue;
        final inside = p.posix.joinAll(
          p.split(p.relative(entity.path, from: dir)),
        );
        if (!givesWay(inside, state)) result.add(inside);
      }
    }
    return result.toList()..sort();
  }

  bool _isJunctionTo(String dir, String path, String target) {
    final full = p.join(dir, path);
    return isJunction(full) && Link(full).targetSync() == target;
  }

  /// Paths of [files] that [target], where the junction at [path] leads, now
  /// holds with another content: writing them again would lose it.
  Future<Iterable<String>> _changedBehind(
    String path,
    String target,
    Map<String, String> files,
  ) async {
    if (!Directory(target).existsSync()) return [path];
    final behind = {
      for (final MapEntry(key: name, value: state) in files.entries)
        if (p.isWithin(path, name) &&
            (_holdsFile(state) || _junction(state) != null))
          p.posix.joinAll(p.split(p.relative(name, from: path))): name,
    };
    final now = await WorktreeSnapshotReader(
      _runner,
    ).contents(target, behind.keys, store: _store);
    return [
      for (final MapEntry(:key, value: name) in behind.entries)
        if (now[key] != SavedFile.absent &&
            !SavedFile.isStill(files[name], now[key]))
          name,
    ];
  }

  FileSystemEntityType _type(String dir, String path) =>
      FileSystemEntity.typeSync(p.join(dir, path), followLinks: false);

  /// Writes [files]. In a folder that is not the one they come from, what is
  /// behind a junction stays there: without [junctions], as in a plain folder.
  Future<void> files(
    String dir,
    Map<String, String> files, {
    bool junctions = true,
  }) async {
    final byLength = files.keys.sorted((a, b) => a.length - b.length);
    for (final path in byLength.reversed) {
      if (_isEmpty(files[path]!)) await _remove(dir, path);
    }
    for (final path in junctions ? byLength : const <String>[]) {
      final target = _junction(files[path]!);
      if (target == null || _isJunctionTo(dir, path, target)) continue;
      await _makeRoom(dir, path);
      await createJunction(p.join(dir, path), target);
    }
    final temporary = await _store.temporary();
    try {
      final contents = <(String, bool), Map<String, String?>>{};
      for (final MapEntry(key: path, value: state) in files.entries) {
        final [kind, ...rest] = state.split(' ');
        if (kind == SavedFile.file || kind == SavedFile.executable) {
          final key = (rest.first, kind == SavedFile.executable);
          contents.putIfAbsent(key, () => {})[path] = rest.elementAtOrNull(1);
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
        final byMode = <String?, List<(String from, String path)>>{};
        for (final MapEntry(:key, value: paths) in contents.entries) {
          for (final MapEntry(key: path, value: mode) in paths.entries) {
            if (attributes(path) != first) continue;
            byMode.putIfAbsent(mode, () => []).add((extracted[key]!, path));
          }
        }
        for (final MapEntry(key: mode, value: copies) in byMode.entries) {
          // A copy starts with the permissions of what it is copied from, so
          // nobody can read it before it has its own.
          await _permit(mode, {for (final (from, _) in copies) from});
          for (final (from, path) in copies) {
            await _makeRoom(dir, path);
            await File(from).copy(p.join(dir, path));
          }
          await _permit(mode, {for (final (_, to) in copies) p.join(dir, to)});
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
        final link = Link(p.join(dir, path));
        final target = state.substring(SavedFile.link.length + 1);
        if (gitType(link.path) == FileSystemEntityType.link &&
            link.targetSync() == target) {
          continue;
        }
        await _makeRoom(dir, path);
        await link.create(target);
      }
      for (final path in byLength) {
        if (files[path] != SavedFile.folder) continue;
        // Git shows a submodule without its folder as deleted.
        try {
          await Directory(p.join(dir, path)).create(recursive: true);
        } on FileSystemException {
          // Something else is there now, and an empty folder can wait.
        }
      }
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  /// Gives [files] the permissions [mode], in octal, where files have them.
  Future<void> _permit(String? mode, Set<String> files) async {
    if (mode == null || Platform.isWindows) return;
    for (final batch in files.slices(200)) {
      final result = await Process.run('chmod', [mode, '--', ...batch]);
      if (result.exitCode != 0) {
        throw FileSystemException('Could not set permissions', batch.first);
      }
    }
  }

  /// Deletes the file at [path] and the folders this leaves empty.
  Future<void> _remove(String dir, String path) async {
    final full = p.join(dir, path);
    for (
      var parent = p.dirname(full);
      p.isWithin(dir, parent);
      parent = p.dirname(parent)
    ) {
      // Not a path of this worktree, but of where the link leads.
      if (gitType(parent) == FileSystemEntityType.link) return;
    }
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
      p.isWithin(dir, parent) &&
          !FileSystemEntity.isLinkSync(parent) &&
          Directory(parent).listSync().isEmpty;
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
