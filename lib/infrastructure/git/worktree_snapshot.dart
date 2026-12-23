import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:path/path.dart' as p;

/// Untracked files saved with a restore point, in total.
const untrackedSaveLimit = 200 * 1024 * 1024;

/// Files git keeps in the worktree's git folder while a merge, cherry-pick or
/// revert waits for the user.
const operationFiles = [
  'MERGE_HEAD',
  'MERGE_MSG',
  'MERGE_MODE',
  'CHERRY_PICK_HEAD',
  'REVERT_HEAD',
];

const _emptyBlobs = {
  'e69de29bb2d1d6434b8b29ae775ad8c2e48c5391',
  '473a0f4c3be8a93681a267e3b1e9a7dcda1185436fe141f7749120a303721813',
};

/// Flags kept with the entries of a path in [WorktreeSnapshot.index].
const skipWorktreeFlag = 'skip-worktree';
const intentToAddFlag = 'intent-to-add';

/// What a path holds on disk, as written in [WorktreeSnapshot.files]: one of
/// these words, or one of them followed by a space and its content.
abstract final class SavedFile {
  /// Nothing there.
  static const absent = 'absent';

  /// A folder: no file of its own.
  static const folder = 'folder';

  /// Reached through a link to a folder, so not a path of this worktree.
  static const behindLink = 'behind-link';

  /// A submodule, whose content is not saved.
  static const submodule = 'submodule';

  /// Too large to save, or not saveable; accepted by the user.
  static const uncovered = 'uncovered';

  /// `file <blob>` and `exec <blob>`: the raw bytes.
  static const file = 'file';
  static const executable = 'exec';

  /// `link <target>`.
  static const link = 'link';

  /// `clean <mode> <blob>`: git writes it again from that index entry.
  static const clean = 'clean';
}

/// The state of one worktree, limited to the paths an action can write.
final class WorktreeSnapshot {
  const WorktreeSnapshot({
    required this.path,
    required this.gitDir,
    this.branch,
    this.sha,
    this.operation = const {},
    this.rebasing = false,
    this.index = const {},
    this.files = const {},
    this.blobs = const [],
    this.config,
    this.sparse,
  });

  factory WorktreeSnapshot.fromJson(Map<String, dynamic> json) =>
      WorktreeSnapshot(
        path: json['path'] as String,
        gitDir: json['gitDir'] as String,
        branch: json['branch'] as String?,
        sha: json['sha'] as String?,
        operation: (json['operation'] as Map).cast(),
        rebasing: json['rebasing'] as bool,
        index: (json['index'] as Map).cast(),
        files: (json['files'] as Map).cast(),
        blobs: (json['blobs'] as List).cast(),
        config: json['config'] as String?,
        sparse: json['sparse'] as String?,
      );

  final String path;

  /// Name of the worktree's git folder inside the common one.
  final String gitDir;

  /// Full name of the branch HEAD is on, or null when it is detached.
  final String? branch;

  /// Commit of HEAD, or null on a branch without commits.
  final String? sha;

  /// Content of each present [operationFiles] entry, in base64.
  final Map<String, String> operation;
  final bool rebasing;

  /// `<mode> <blob> <stage>` lines and flags of each path; empty when the
  /// path is not in the index.
  final Map<String, String> index;

  /// What each path holds, as [SavedFile] describes.
  final Map<String, String> files;

  /// Staged contents that differ from HEAD, saved with the point.
  final List<String> blobs;

  /// Per-worktree configuration and sparse patterns, in base64.
  final String? config;
  final String? sparse;

  /// Commits only the operation under way may keep alive.
  Iterable<String> get operationCommits => [
    for (final name in ['MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD'])
      if (operation[name] case final content?)
        ...const LineSplitter().convert(utf8.decode(base64Decode(content))),
  ];

  Map<String, dynamic> toJson() => {
    'path': path,
    'gitDir': gitDir,
    'branch': branch,
    'sha': sha,
    'operation': operation,
    'rebasing': rebasing,
    'index': index,
    'files': files,
    'blobs': blobs,
    'config': config,
    'sparse': sparse,
  };
}

/// What `git status` says about one path.
final class PathStatus {
  const PathStatus(
    this.index, {
    this.submodule = false,
    this.untracked = false,
  });

  /// First status letter; `?` not in the index nor in HEAD, `u` unmerged, `.`
  /// same as HEAD.
  final String index;
  final bool submodule;

  /// On disk and not in the index. When [index] is `D`, the file is there
  /// again after its deletion was staged.
  final bool untracked;
}

/// The paths an action can write in one worktree.
typedef WrittenPaths = ({
  Set<String> index,
  Set<String> files,
  Map<String, PathStatus> status,
});

/// Reads [WorktreeSnapshot]s without changing the index or any file.
final class WorktreeSnapshotReader {
  const WorktreeSnapshotReader(this._runner, {this.gitArgs = const []});
  final GitProcessRunner _runner;

  /// Selects a repository the working folder does not point to.
  final List<String> gitArgs;

  Future<String> _run(String dir, List<String> args) =>
      _runner.run(dir, [...gitArgs, ...args]);

  Future<({String common, String own})> gitDirs(String dir) async {
    final lines = const LineSplitter().convert(
      await _run(dir, [
        'rev-parse',
        '--path-format=absolute',
        '--git-common-dir',
        '--git-dir',
      ]),
    );
    // Before 2.31 git prints the option it does not know, then the paths as
    // seen from [dir].
    final [common, own] = lines.sublist(lines.length - 2);
    return (
      common: p.normalize(p.join(dir, common)),
      own: p.normalize(p.join(dir, own)),
    );
  }

  Future<String> root(String dir) async =>
      (await _run(dir, ['rev-parse', '--show-toplevel'])).trim();

  /// Resolves the scopes of [writes] to the paths they stand for now.
  Future<WrittenPaths> resolve(String dir, RestoreWriteSet writes) async {
    final named = <String>{
      ...writes.paths,
      if (writes.stash case final stash?) ...await _stashed(dir, stash),
      if (writes.target case final target?) ...await _changedBy(dir, target),
    };
    final whole = [
      writes.index,
      writes.files,
    ].any((s) => s == RestoreScope.changed || s == RestoreScope.everything);
    final reported = whole || named.isNotEmpty
        ? await status(dir, whole ? null : named)
        : const <String, PathStatus>{};
    // A named folder, or a file that became one, stands for what is in it.
    final expanded = <String>{};
    for (final name in named) {
      final bare = name.endsWith('/')
          ? name.substring(0, name.length - 1)
          : name;
      final type = FileSystemEntity.typeSync(
        p.join(dir, bare),
        followLinks: false,
      );
      if (type == FileSystemEntityType.directory) {
        expanded.addAll(reported.keys.where((k) => k.startsWith('$bare/')));
      }
      if (!name.endsWith('/')) expanded.add(name);
    }
    Set<String> paths(RestoreScope scope) => switch (scope) {
      RestoreScope.none => const {},
      RestoreScope.listed => expanded,
      RestoreScope.changed => {
        ...expanded,
        for (final MapEntry(:key, :value) in reported.entries)
          if (value.index != '?') key,
      },
      RestoreScope.everything => {...expanded, ...reported.keys},
    };
    final files = paths(writes.files);
    return (
      index: paths(writes.index).where((path) => !path.endsWith('/')).toSet(),
      files: writes.files == RestoreScope.changed
          ? {...files, ..._inTheWay(files, reported)}
          : files,
      status: reported,
    );
  }

  /// Untracked files git deletes to write [paths]: those in a folder where a
  /// file goes, and those where a folder goes.
  Iterable<String> _inTheWay(
    Set<String> paths,
    Map<String, PathStatus> reported,
  ) {
    Iterable<String> parents(String path) sync* {
      for (
        var parent = p.posix.dirname(path);
        parent != '.';
        parent = p.posix.dirname(parent)
      ) {
        yield parent;
      }
    }

    final folders = {for (final path in paths) ...parents(path)};
    return [
      for (final MapEntry(key: path, value: status) in reported.entries)
        if (status.untracked &&
            (folders.contains(path) ||
                // A nested repository ends with a slash.
                paths.contains(p.posix.normalize(path)) ||
                parents(path).any(paths.contains)))
          path,
    ];
  }

  /// Untracked files of [paths] left out of a restore point: the largest ones
  /// once the total passes [untrackedSaveLimit], and what git cannot name or
  /// open as a file.
  List<String> uncovered(String dir, WrittenPaths paths) {
    final result = <String>[];
    final sizes = <String, int>{};
    for (final path in paths.files) {
      if (!(paths.status[path]?.untracked ?? false)) continue;
      if (path.endsWith('/') || invalidPaths([path])) {
        result.add(path);
      } else {
        final full = p.join(dir, path);
        sizes[path] =
            FileSystemEntity.typeSync(full, followLinks: false) ==
                FileSystemEntityType.file
            ? File(full).lengthSync()
            : 0;
      }
    }
    var total = 0;
    final bySize = sizes.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    for (final MapEntry(key: path, value: size) in bySize) {
      total += size;
      if (total > untrackedSaveLimit) result.add(path);
    }
    return result..sort();
  }

  /// Reads the state of the worktree at [dir]. With a [store], this is the
  /// state before an action: the bytes git could not rebuild are saved there,
  /// and the status in [paths] must be current.
  Future<WorktreeSnapshot> read(
    String dir,
    WrittenPaths paths, {
    Set<String> uncovered = const {},
    RestorePointStore? store,
  }) async {
    final dirs = await gitDirs(dir);
    final current = await head(dir);
    final index = await _index(dir, paths.index);
    final entries = store == null
        ? const <String, String>{}
        : {
            ...index,
            ...await _index(
              dir,
              paths.files
                  .where(
                    (path) =>
                        !index.containsKey(path) &&
                        !paths.status.containsKey(path),
                  )
                  .toSet(),
            ),
          };
    final files = <String, String>{};
    final raw = <String>[];
    for (final path in paths.files) {
      final status = paths.status[path];
      final entry = const LineSplitter()
          .convert(entries[path] ?? '')
          .where((line) => line.contains(' '))
          .firstOrNull
          ?.split(' ');
      if (uncovered.contains(path)) {
        files[path] = SavedFile.uncovered;
      } else if ((status?.submodule ?? false) || entry?.first == '160000') {
        files[path] = SavedFile.submodule;
      } else if (status == null &&
          entry != null &&
          !entries[path]!.contains(skipWorktreeFlag)) {
        files[path] = '${SavedFile.clean} ${entry[0]} ${entry[1]}';
      } else {
        raw.add(path);
      }
    }
    files.addAll(await contents(dir, raw, store: store));
    final blobs = {
      if (store != null)
        for (final MapEntry(key: path, value: lines) in index.entries)
          if ((paths.status[path]?.index ?? '.') != '.')
            for (final line in const LineSplitter().convert(lines))
              if (line.contains(' ') && !line.startsWith('160000'))
                line.split(' ')[1],
    };
    await store?.saveBlobs(dir, gitArgs, blobs);
    return WorktreeSnapshot(
      path: dir,
      gitDir: p.relative(dirs.own, from: dirs.common),
      branch: current.branch,
      sha: current.sha,
      operation: {
        for (final name in operationFiles) name: ?_base64(dirs.own, name),
      },
      rebasing: [
        'rebase-merge',
        'rebase-apply',
      ].any((name) => Directory(p.join(dirs.own, name)).existsSync()),
      index: index,
      files: files,
      blobs: blobs.toList(),
      config: _base64(dirs.own, 'config.worktree'),
      sparse: _base64(dirs.own, p.join('info', 'sparse-checkout')),
    );
  }

  /// What each of [paths] holds now, by its raw bytes.
  Future<Map<String, String>> contents(
    String dir,
    Iterable<String> paths, {
    RestorePointStore? store,
  }) async {
    final result = <String, String>{};
    final files = <String, FileStat>{};
    final links = <String, bool>{};
    for (final path in paths) {
      final full = p.join(dir, path);
      final type = FileSystemEntity.typeSync(full, followLinks: false);
      if (_behindLink(dir, p.posix.dirname(path), links)) {
        result[path] = SavedFile.behindLink;
      } else if (type == FileSystemEntityType.notFound) {
        result[path] = SavedFile.absent;
      } else if (type == FileSystemEntityType.directory) {
        result[path] = SavedFile.folder;
      } else if (type == FileSystemEntityType.link) {
        result[path] = '${SavedFile.link} ${Link(full).targetSync()}';
      } else if (type == FileSystemEntityType.file) {
        files[path] = FileStat.statSync(full);
      } else {
        throw FileSystemException('Cannot save a $type', full);
      }
    }
    if (files.isEmpty) return result;
    if (invalidPaths(files.keys)) {
      throw const FormatException(
        'A changed file has a name that cannot be passed to Git.',
      );
    }
    final shas = const LineSplitter().convert(
      await _runner.runWithStdin(dir, [
        '-c',
        'core.longpaths=true',
        if (store != null) '--git-dir=${store.path}',
        'hash-object',
        if (store != null) '-w',
        '--no-filters',
        '--stdin-paths',
      ], files.keys.map((path) => '${_quoted(path)}\n').join()),
    );
    var i = 0;
    for (final MapEntry(key: path, value: stat) in files.entries) {
      if (store != null) {
        final now = FileStat.statSync(p.join(dir, path));
        if (now.size != stat.size || now.modified != stat.modified) {
          throw FileSystemException('The file changed while it was read', path);
        }
      }
      final executable = !Platform.isWindows && stat.mode & 0x49 != 0;
      result[path] =
          '${executable ? SavedFile.executable : SavedFile.file} '
          '${shas[i++]}';
    }
    return result;
  }

  /// Whether the worktree holds a submodule git would lose with it.
  Future<bool> hasSubmodules(String dir) async {
    final modules = Directory(p.join((await gitDirs(dir)).own, 'modules'));
    if (modules.existsSync() && modules.listSync().isNotEmpty) return true;
    final entries = await _run(dir, ['ls-files', '-s', '-z']);
    return entries
        .split('\x00')
        .where((line) => line.startsWith('160000 '))
        .map((line) => line.substring(line.indexOf('\t') + 1))
        .any(
          (path) =>
              FileSystemEntity.typeSync(p.join(dir, path, '.git')) !=
              FileSystemEntityType.notFound,
        );
  }

  /// Why git still needs [branch] in some worktree of the repository at [dir],
  /// although `git worktree list` does not name it there; null when it does
  /// not. HEAD is detached during a rebase or a bisect, and is listed with the
  /// branch behind an alias.
  Future<String?> branchUse(String dir, String branch) async {
    final common = (await gitDirs(dir)).common;
    final ref = 'refs/heads/$branch';
    final alias = await _runner.capture(dir, ['symbolic-ref', '-q', ref]);
    List<String> lines(String gitDir, String name) {
      final file = File(p.join(gitDir, name));
      return file.existsSync()
          ? const LineSplitter().convert(
              utf8.decode(file.readAsBytesSync(), allowMalformed: true),
            )
          : const [];
    }

    final linked = Directory(p.join(common, 'worktrees'));
    for (final gitDir in [
      common,
      if (linked.existsSync())
        for (final own in linked.listSync().whereType<Directory>()) own.path,
    ]) {
      final use =
          [
            for (final name in ['head-name', 'update-refs'])
              ...lines(gitDir, p.join('rebase-merge', name)),
            ...lines(gitDir, p.join('rebase-apply', 'head-name')),
          ].contains(ref)
          ? 'Being rebased'
          : lines(gitDir, 'BISECT_START').any({branch, ref}.contains)
          ? 'Being bisected'
          : alias.exitCode == 0 && lines(gitDir, 'HEAD').contains('ref: $ref')
          ? 'Checked out'
          : null;
      if (use == null) continue;
      final folder = linkedWorktree(gitDir);
      return folder == null
          ? '$use in the main worktree'
          : '$use in the worktree $folder';
    }
    return null;
  }

  Future<({String? branch, String? sha})> head(String dir) async {
    Future<String?> optional(List<String> args) async {
      final result = await _runner.capture(dir, [...gitArgs, ...args]);
      final out = (result.stdout as String).trim();
      if (result.exitCode == 0) return out;
      if (result.exitCode == 1) return null;
      throw GitProcessException(
        args,
        result.exitCode,
        result.stderr as String,
      );
    }

    return (
      branch: await optional(['symbolic-ref', '-q', 'HEAD']),
      sha: await optional(['rev-parse', '-q', '--verify', 'HEAD^{commit}']),
    );
  }

  /// Paths [target] changes, compared with HEAD.
  Future<Iterable<String>> _changedBy(String dir, String target) async {
    final sha = (await head(dir)).sha;
    return _names(dir, [
      if (sha == null) 'ls-tree' else ...['diff-tree', '--no-renames'],
      '-r',
      '--name-only',
      '-z',
      ?sha,
      target,
    ]);
  }

  /// Paths in [stash], with its untracked files: `git stash show` lists those
  /// only from git 2.32.
  Future<Iterable<String>> _stashed(String dir, String stash) async {
    const args = ['-r', '--name-only', '-z'];
    final untracked = await _runner.capture(dir, [
      ...gitArgs,
      'rev-parse',
      '-q',
      '--verify',
      '$stash^3',
    ]);
    return [
      ...await _names(dir, [
        'diff-tree',
        '--no-renames',
        ...args,
        '$stash^1',
        stash,
      ]),
      if (untracked.exitCode == 0)
        ...await _names(dir, ['ls-tree', ...args, '$stash^3']),
    ];
  }

  Future<Iterable<String>> _names(String dir, List<String> args) async =>
      (await _run(
        dir,
        args,
      )).split('\x00').where((path) => path.isNotEmpty);

  /// The pathspecs that limit [args] to [paths], or none when they do not fit
  /// on one command line: the caller then filters the full answer.
  List<String> _limit(List<String> args, Iterable<String> paths) {
    final batches = pathBatches(args, paths.toList()).take(2).toList();
    return batches.length == 1 ? ['--', ...batches.single] : const [];
  }

  /// What git reports for the paths in [only], or for all of them.
  Future<Map<String, PathStatus>> status(
    String dir,
    Iterable<String>? only,
  ) async {
    const args = [
      '--no-optional-locks',
      '--literal-pathspecs',
      '-c',
      'status.showStash=false',
      'status',
      '--porcelain=v2',
      '-z',
      '--untracked-files=all',
      '--no-renames',
    ];
    final out = await _run(dir, [
      ...args,
      if (only != null) ..._limit(args, only),
    ]);
    final result = <String, PathStatus>{};
    for (final record in out.split('\x00')) {
      if (record.isEmpty) continue;
      final fields = record.split(' ');
      switch (fields[0]) {
        case '1':
          result[fields.sublist(8).join(' ')] = PathStatus(
            fields[1][0],
            submodule: fields.sublist(3, 6).contains('160000'),
          );
        case 'u':
          result[fields.sublist(10).join(' ')] = PathStatus(
            'u',
            submodule: fields.sublist(3, 7).contains('160000'),
          );
        case '?':
          final path = record.substring(2);
          result[path] = PathStatus(
            result[path]?.index ?? '?',
            untracked: true,
          );
        case '#':
          break; // A header, which a setting can turn on.
        default:
          throw FormatException('Unexpected git status record: $record');
      }
    }
    return result;
  }

  Future<Map<String, String>> _index(String dir, Set<String> paths) async {
    if (paths.isEmpty) return const {};
    const args = ['--literal-pathspecs', 'ls-files', '-s', '-t', '-z'];
    final out = await _run(dir, [...args, ..._limit(args, paths)]);
    final result = {for (final path in paths) path: ''};
    final empty = <String>{};
    for (final record in out.split('\x00')) {
      final tab = record.indexOf('\t');
      if (tab < 0) continue;
      final path = record.substring(tab + 1);
      if (!paths.contains(path)) continue;
      final [tag, mode, sha, stage] = record.substring(0, tab).split(' ');
      final flag = tag == 'S' ? '$skipWorktreeFlag\n' : '';
      result[path] = '${result[path]}$mode $sha $stage\n$flag';
      if (_emptyBlobs.contains(sha)) empty.add(path);
    }
    // `git add -N` leaves an empty entry that only status tells apart.
    if (empty.isNotEmpty) {
      final out = await _run(dir, [
        '--no-optional-locks',
        '--literal-pathspecs',
        'status',
        '--porcelain=v2',
        '-z',
        '--untracked-files=no',
        '--no-renames',
        ..._limit(args, empty),
      ]);
      for (final record in out.split('\x00')) {
        if (!record.startsWith('1 .A ')) continue;
        final path = record.split(' ').sublist(8).join(' ');
        if (empty.contains(path)) {
          result[path] = '${result[path]}$intentToAddFlag\n';
        }
      }
    }
    return result;
  }

  bool _behindLink(String dir, String parent, Map<String, bool> known) {
    if (parent == '.') return false;
    return known[parent] ??=
        _behindLink(dir, p.posix.dirname(parent), known) ||
        FileSystemEntity.isLinkSync(p.join(dir, parent));
  }

  String? _base64(String gitDir, String name) {
    final file = File(p.join(gitDir, name));
    return file.existsSync() ? base64Encode(file.readAsBytesSync()) : null;
  }
}

/// Folder of the linked worktree whose own git folder is [gitDir], as git
/// wrote it there; null for the main one.
String? linkedWorktree(String gitDir) {
  final pointer = File(p.join(gitDir, 'gitdir'));
  if (!pointer.existsSync()) return null;
  final target = p.join(gitDir, pointer.readAsStringSync().trim());
  return p.dirname(p.normalize(target));
}

/// [path] as `--stdin-paths` reads it: git unquotes C-style names.
String _quoted(String path) {
  if (!path.startsWith('"') && !path.contains(RegExp(r'[\r\n]'))) return path;
  final escaped = path
      .replaceAll(r'\', r'\\')
      .replaceAll('"', r'\"')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r');
  return '"$escaped"';
}
