import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/junction.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/waiting_point.dart';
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
  WaitingPoint.file,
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

  /// Reached through a symbolic link to a folder, so not a path of this
  /// worktree.
  static const behindLink = 'behind-link';

  /// A submodule, whose content is not saved.
  static const submodule = 'submodule';

  /// Too large to save, or not saveable; accepted by the user.
  static const uncovered = 'uncovered';

  /// `file <blob>` and `exec <blob>`: the raw bytes. Outside Windows the
  /// permissions follow, in octal; points of 1.15.0 do not have them.
  static const file = 'file';
  static const executable = 'exec';

  /// `link <target>`.
  static const link = 'link';

  /// `junction <target>`: a folder of Windows whose content is elsewhere. Git
  /// writes through it, so the paths behind it are saved as well.
  static const junction = 'junction';

  /// `clean <mode> <blob>`: git writes it again from that index entry.
  static const clean = 'clean';

  /// Whether [now] is what [saved] says, as far as [saved] says it.
  static bool isStill(String? saved, String? now) =>
      saved == now ||
      saved != null &&
          now != null &&
          saved.split(' ').length == 2 &&
          (saved.startsWith('$file ') || saved.startsWith('$executable ')) &&
          now.startsWith('$saved ');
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

  /// [operation] without the app's own note, which says nothing of the state.
  Map<String, String> get gitOperation =>
      {...operation}..remove(WaitingPoint.file);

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
    this.file = false,
    this.modified = false,
    this.untracked = false,
  });

  /// First status letter; `?` not in the index nor in HEAD, `u` unmerged, `.`
  /// same as HEAD.
  final String index;
  final bool submodule;

  /// A file or link in HEAD or in the index.
  final bool file;

  /// What is on disk differs from the index.
  final bool modified;

  /// On disk and not in the index. When [index] is `D`, the file is there
  /// again after its deletion was staged.
  final bool untracked;
}

/// What git shows as the mode of a path that is not there.
const _noMode = '000000';

bool _isFileMode(String mode) => mode != _noMode && mode != '160000';

/// The paths an action can write in one worktree.
typedef WrittenPaths = ({
  Set<String> index,
  Set<String> files,
  Map<String, PathStatus> status,
});

/// Reads [WorktreeSnapshot]s without changing the index or any file but the
/// app's own note of an operation that is over.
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

  /// The folders of the worktree at [dir] and where its HEAD is, in one
  /// command; null when HEAD has no commit yet.
  Future<
    ({String common, String own, String root, String? branch, String sha})?
  >
  place(String dir) async {
    final result = await _runner.capture(dir, [
      ...gitArgs,
      'rev-parse',
      '--path-format=absolute',
      '--git-common-dir',
      '--git-dir',
      '--show-toplevel',
      'HEAD^{commit}',
      '--symbolic-full-name',
      'HEAD',
    ]);
    if (result.exitCode != 0) return null;
    final lines = const LineSplitter().convert(result.stdout as String);
    if (lines.length < 5) return null;
    // As in [gitDirs], an old git prints the option it does not know.
    final [common, own, root, sha, branch] = lines.sublist(lines.length - 5);
    return (
      common: p.normalize(p.join(dir, common)),
      own: p.normalize(p.join(dir, own)),
      root: root,
      branch: branch == 'HEAD' ? null : branch,
      sha: sha,
    );
  }

  Future<String> root(String dir) async =>
      (await _run(dir, ['rev-parse', '--show-toplevel'])).trim();

  /// Resolves the scopes of [writes] to the paths they stand for now.
  Future<WrittenPaths> resolve(String dir, RestoreWriteSet writes) async {
    final modes = [
      if (writes.stash case final stash?) ...await _stashed(dir, stash),
      if (writes.target case final target?) await _changedBy(dir, target),
    ];
    final named = <String>{
      ...writes.paths,
      for (final source in modes) ...source.keys,
    };
    final whole = [
      writes.index,
      writes.files,
    ].any((s) => s == RestoreScope.changed || s == RestoreScope.everything);
    final reported = whole || named.isNotEmpty
        ? await status(dir, whole ? null : named)
        : const <String, PathStatus>{};
    bool isEntry(String path) =>
        reported.containsKey(path) ||
        modes.any((source) => source.containsKey(path));
    final folders = {
      for (final path in writes.paths)
        if (!path.endsWith('/') &&
            !isEntry(path) &&
            gitType(p.join(dir, path)) == FileSystemEntityType.directory)
          path,
    };
    // Next to a target the paths are those of commits, and a rebase can write
    // a file on its way where the index has a folder now.
    final unknown = await _notInIndex(
      dir,
      folders,
      orHolds: writes.target != null,
    );
    bool fileGoes(String path) =>
        modes.any((source) => _isFileMode(source[path] ?? _noMode)) ||
        (reported[path]?.file ?? false) ||
        unknown.contains(path);
    // A named folder, or a file that became one, stands for what is in it. Git
    // leaves the folder of a submodule alone.
    final expanded = <String>{};
    for (final name in named) {
      final bare = name.endsWith('/')
          ? name.substring(0, name.length - 1)
          : name;
      if (gitType(p.join(dir, bare)) == FileSystemEntityType.directory &&
          (name.endsWith('/') || fileGoes(bare) || !isEntry(bare))) {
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
    final folded = {for (final path in files) path.toLowerCase(): path};
    final more = {
      ..._inTheWay(dir, files, fileGoes),
      for (final MapEntry(key: path, value: status) in reported.entries)
        if (status.untracked && otherCase(dir, path, folded) != null) path,
    }.difference(files);
    final lossless = {
      if (writes.files != RestoreScope.everything)
        for (final path in {...files, ...more})
          if (path.endsWith('/') &&
              !writes.paths.contains(path) &&
              await _isCleanSubmodule(dir, path, reported))
            path,
    };
    return (
      index: paths(writes.index).where((path) => !path.endsWith('/')).toSet(),
      files: {...files, ...more}.difference(lossless),
      status: {
        // What git reports nothing about is clean, and [read] saves the bytes
        // of what it gets a status for.
        if (writes.bytes)
          for (final path in files) path: const PathStatus('.', file: true),
        for (final path in more) path: const PathStatus('?', untracked: true),
        ...reported,
      },
    );
  }

  /// Those of [folders], which are on disk, that no index entry is or, unless
  /// [orHolds], is in: a file an action names there has yet to be written. The
  /// entry of a submodule is its folder.
  Future<Set<String>> _notInIndex(
    String dir,
    Set<String> folders, {
    required bool orHolds,
  }) async {
    if (folders.isEmpty) return const {};
    const args = ['--literal-pathspecs', 'ls-files', '-z'];
    final entries = await _names(dir, [...args, ..._limit(args, folders)]);
    return {
      for (final folder in folders)
        if (!entries.any(
          (e) => e == folder || (!orHolds && e.startsWith('$folder/')),
        ))
          folder,
    };
  }

  /// Untracked files git removes to write [paths]: a file or link where one of
  /// their folders goes, and what a folder holds where [fileGoes]. The disk is
  /// asked, because git replaces what is there: it also knows ignored files and
  /// names in another case. With them, the junctions on the way.
  Set<String> _inTheWay(
    String dir,
    Set<String> paths,
    bool Function(String path) fileGoes,
  ) {
    final known = <String, String?>{};
    final junctions = <String>{};
    String? above(String path) {
      final parent = p.posix.dirname(path);
      if (parent == '.') return null;
      if (known.containsKey(parent)) return known[parent];
      if (above(parent) case final file?) return known[parent] = file;
      final full = p.join(dir, parent);
      final type = gitType(full);
      if (type == FileSystemEntityType.directory && isJunction(full)) {
        junctions.add(_nameOnDisk(dir, parent));
      }
      return known[parent] =
          type == FileSystemEntityType.file || type == FileSystemEntityType.link
          ? _nameOnDisk(dir, parent)
          : null;
    }

    return {
      for (final path in paths)
        if (above(path) case final file?)
          file
        else if (fileGoes(path) &&
            gitType(p.join(dir, path)) == FileSystemEntityType.directory)
          ..._filesIn(dir, _nameOnDisk(dir, path)),
      ...junctions,
    };
  }

  /// [path], which exists, as its folders spell it.
  String _nameOnDisk(String dir, String path) {
    var result = '';
    for (final part in p.posix.split(path)) {
      final names = [
        for (final entity in Directory(
          p.join(dir, result),
        ).listSync(followLinks: false))
          p.basename(entity.path),
      ];
      final name = names.contains(part)
          ? part
          : names.firstWhere(
              (name) => name.toLowerCase() == part.toLowerCase(),
              orElse: () => part,
            );
      result = p.posix.join(result, name);
    }
    return result;
  }

  /// Files and links in [folder]; a repository in it stays whole, and ends
  /// with a slash as in `git status`. A junction comes with what is behind it,
  /// unless it leads back to one of [behind].
  Iterable<String> _filesIn(
    String dir,
    String folder, [
    Set<String> behind = const {},
  ]) sync* {
    final full = p.join(dir, folder);
    if (FileSystemEntity.typeSync(p.join(full, '.git')) !=
        FileSystemEntityType.notFound) {
      yield '$folder/';
      return;
    }
    var inside = behind;
    if (isJunction(full)) {
      yield folder;
      if (!Directory(full).existsSync()) return;
      final target = Directory(full).resolveSymbolicLinksSync();
      if (behind.contains(target)) return;
      inside = {...behind, target};
    }
    for (final entity in Directory(full).listSync(followLinks: false)) {
      final path = p.posix.join(folder, p.basename(entity.path));
      if (gitType(entity.path) == FileSystemEntityType.directory) {
        yield* _filesIn(dir, path, inside);
      } else {
        yield path;
      }
    }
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
    final place = await this.place(dir);
    final dirs = place == null
        ? await gitDirs(dir)
        : (common: place.common, own: place.own);
    final current = place == null
        ? await head(dir)
        : (branch: place.branch, sha: place.sha);
    WaitingPoint.current(dirs.own, current.sha);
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
      } else if (status?.submodule ?? false) {
        files[path] = SavedFile.submodule;
      } else if (status == null &&
          entry != null &&
          entry.first != '160000' &&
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
      final type = gitType(full);
      if (_behindLink(dir, p.posix.dirname(path), links)) {
        result[path] = SavedFile.behindLink;
      } else if (type == FileSystemEntityType.notFound) {
        result[path] = SavedFile.absent;
      } else if (type == FileSystemEntityType.directory) {
        result[path] = isJunction(full)
            ? '${SavedFile.junction} ${Link(full).targetSync()}'
            : SavedFile.folder;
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
      final mode = Platform.isWindows
          ? ''
          : ' ${(stat.mode & 0x1FF).toRadixString(8)}';
      result[path] =
          '${executable ? SavedFile.executable : SavedFile.file} '
          '${shas[i++]}$mode';
    }
    return result;
  }

  /// Whether the worktree holds a submodule git would lose with it.
  Future<bool> hasSubmodules(String dir) async {
    final modules = Directory(p.join((await gitDirs(dir)).own, 'modules'));
    if (modules.existsSync() && modules.listSync().isNotEmpty) return true;
    return (await _submodules(dir)).isNotEmpty;
  }

  /// Submodules of the worktree at [dir] that have their files.
  Future<List<String>> _submodules(String dir) async => [
    for (final line in await _names(dir, ['ls-files', '-s', '-z']))
      if (line.startsWith('160000 '))
        if (line.substring(line.indexOf('\t') + 1) case final path
            when FileSystemEntity.typeSync(p.join(dir, path, '.git')) !=
                FileSystemEntityType.notFound)
          path,
  ];

  /// Whether nothing is lost with the folder of [path], which ends with a
  /// slash: its repository stays in the git folder of the worktree at [dir],
  /// and it holds nothing else.
  Future<bool> _isCleanSubmodule(
    String dir,
    String path,
    Map<String, PathStatus> reported,
  ) async {
    final bare = path.substring(0, path.length - 1);
    if (reported[bare]?.modified ?? false) return false;
    return _isClean(
      p.join(dir, bare),
      p.join((await gitDirs(dir)).own, 'modules'),
    );
  }

  Future<bool> _isClean(String folder, String modules) async {
    // A repository of its own has a folder there.
    if (FileSystemEntity.typeSync(p.join(folder, '.git'), followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    try {
      if (!p.isWithin(modules, (await gitDirs(folder)).own)) return false;
      final changes = await _run(folder, [
        '--no-optional-locks',
        '-c',
        'status.showStash=false',
        'status',
        '--porcelain=v2',
        '-z',
        '--untracked-files=all',
        '--ignored=matching',
        '--ignore-submodules=none',
      ]);
      if (changes.isNotEmpty) return false;
      for (final inner in await _submodules(folder)) {
        if (!await _isClean(p.join(folder, inner), modules)) return false;
      }
      return true;
    } on GitProcessException {
      return false; // Git cannot read it, so nobody knows what it holds.
    }
  }

  /// Why the app or git still needs [branch] in some worktree of the repository
  /// at [dir], as [stackUse] and [gitUse] tell.
  Future<String?> branchUse(String dir, String branch) async =>
      await stackUse(dir, branch) ?? await gitUse(dir, branch);

  /// Which worktree of the repository at [dir] has an update of a stack with
  /// [branch] that is not over; null when none has.
  Future<String?> stackUse(String dir, String branch) async {
    final common = (await gitDirs(dir)).common;
    final same = _sameBranch(common);
    for (final gitDir in _worktreeDirs(common)) {
      final file = File(p.join(gitDir, stackStateFile));
      if (!file.existsSync()) continue;
      Object? state;
      try {
        state = jsonDecode(file.readAsStringSync());
      } on FormatException {
        // Edited by hand: nothing goes on from it.
        continue;
      }
      if (state case {'moves': final List<dynamic> moves}
          when moves.any(
            (move) => switch (move) {
              {'branch': final String name} => same(name, branch),
              _ => false,
            },
          )) {
        return _usedIn(gitDir, 'Being updated with its stack');
      }
    }
    return null;
  }

  /// The git folders of all worktrees of the repository with the folder
  /// [common].
  List<String> _worktreeDirs(String common) {
    final linked = Directory(p.join(common, 'worktrees'));
    return [
      common,
      if (linked.existsSync())
        for (final own in linked.listSync().whereType<Directory>()) own.path,
    ];
  }

  String _usedIn(String gitDir, String use) {
    final folder = linkedWorktree(gitDir);
    return folder == null
        ? '$use in the main worktree'
        : '$use in the worktree $folder';
  }

  /// Why git still needs [branch] in some worktree of the repository at [dir],
  /// although `git worktree list` does not name it there; null when it does
  /// not. HEAD is detached during a rebase or a bisect, and is listed with the
  /// branch behind an alias.
  Future<String?> gitUse(String dir, String branch) async {
    final common = (await gitDirs(dir)).common;
    final same = _sameBranch(common);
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

    Future<String?> head(String gitDir) async {
      final args = ['symbolic-ref', '--no-recurse', '-q', 'HEAD'];
      final result = await _runner.capture(dir, ['--git-dir=$gitDir', ...args]);
      // 129 is a usage error: `--no-recurse` needs git 2.39, and refs are
      // always files before that.
      return result.exitCode == 129
          ? lines(gitDir, 'HEAD').firstOrNull?.replaceFirst('ref: ', '')
          : (result.stdout as String).trim();
    }

    for (final gitDir in _worktreeDirs(common)) {
      final use =
          [
            for (final name in ['head-name', 'update-refs'])
              ...lines(gitDir, p.join('rebase-merge', name)),
            ...lines(gitDir, p.join('rebase-apply', 'head-name')),
          ].any((line) => same(line, ref))
          ? 'Being rebased'
          : lines(
              gitDir,
              'BISECT_START',
            ).any((line) => same(line, branch) || same(line, ref))
          ? 'Being bisected'
          : alias.exitCode == 0 && same(await head(gitDir) ?? '', ref)
          ? 'Checked out'
          : null;
      if (use == null) continue;
      return _usedIn(gitDir, use);
    }
    return null;
  }

  /// How git compares branch names in the repository at [dir].
  Future<bool Function(String a, String b)> sameBranch(String dir) async =>
      _sameBranch((await gitDirs(dir)).common);

  /// Branches are files in the folder [common], so names in another case are
  /// the same one where the disk says so, whatever `core.ignorecase` is. A
  /// reftable keeps them apart.
  bool Function(String a, String b) _sameBranch(String common) {
    final ignoreCase =
        Directory(p.join(common, 'REFS')).existsSync() &&
        !Directory(p.join(common, 'reftable')).existsSync();
    bool same(String a, String b) =>
        a == b || ignoreCase && a.toLowerCase() == b.toLowerCase();
    return same;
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

  /// Paths [target] changes, compared with HEAD, with their mode in it.
  Future<Map<String, String>> _changedBy(String dir, String target) async {
    final sha = (await head(dir)).sha;
    return sha == null ? _tree(dir, target) : _diff(dir, sha, target);
  }

  /// Paths in [stash] with their modes, and its untracked files: `git stash
  /// show` lists those only from git 2.32.
  Future<List<Map<String, String>>> _stashed(String dir, String stash) async {
    final untracked = await _runner.capture(dir, [
      ...gitArgs,
      'rev-parse',
      '-q',
      '--verify',
      '$stash^3',
    ]);
    return [
      await _diff(dir, '$stash^1', stash),
      if (untracked.exitCode == 0) await _tree(dir, '$stash^3'),
    ];
  }

  /// Paths that differ between two commits, with their mode in [to].
  Future<Map<String, String>> _diff(String dir, String from, String to) async {
    // `:<old mode> <new mode> <old> <new> <status>`, then the path.
    final records = await _names(dir, [
      'diff-tree',
      '--no-renames',
      '-r',
      '-z',
      from,
      to,
    ]);
    return {
      for (final [change, path] in records.slices(2))
        path: change.split(' ')[1],
    };
  }

  /// Paths that differ between two commits, with their `<mode> <blob>` in
  /// [from], or null where it does not have them.
  Future<Map<String, String?>> moved(
    String dir,
    String from,
    String to,
  ) async {
    final records = await _names(dir, [
      'diff-tree',
      '--no-renames',
      '--no-abbrev',
      '-r',
      '-z',
      from,
      to,
    ]);
    return {
      for (final [change, path] in records.slices(2))
        if (change.substring(1).split(' ') case [final mode, _, final sha, ...])
          path: mode == _noMode ? null : '$mode $sha',
    };
  }

  /// Paths of [commit] with their mode.
  Future<Map<String, String>> _tree(String dir, String commit) async => {
    // `<mode> <type> <object>`, a tab and the path.
    for (final entry in await _names(dir, ['ls-tree', '-r', '-z', commit]))
      entry.substring(entry.indexOf('\t') + 1): entry.split(' ').first,
  };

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
            file: fields.sublist(3, 5).any(_isFileMode),
            modified: fields[1][1] != '.',
          );
        case 'u':
          result[fields.sublist(10).join(' ')] = PathStatus(
            'u',
            submodule: fields.sublist(3, 7).contains('160000'),
            file: fields.sublist(3, 6).any(_isFileMode),
            modified: true,
          );
        case '?':
          final path = record.substring(2);
          result[path] = PathStatus(
            result[path]?.index ?? '?',
            file: result[path]?.file ?? false,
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

  /// The stages of each path in conflict or, when [solved], of each that was
  /// until it was solved, written as in [WorktreeSnapshot.index].
  Future<Map<String, String>> stages(String dir, {bool solved = false}) async {
    final result = <String, String>{};
    for (final record in await _names(dir, [
      'ls-files',
      if (solved) '--resolve-undo' else '--unmerged',
      '-z',
    ])) {
      final tab = record.indexOf('\t');
      final path = record.substring(tab + 1);
      result[path] = '${result[path] ?? ''}${record.substring(0, tab)}\n';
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
        gitType(p.join(dir, parent)) == FileSystemEntityType.link;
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

/// The one of [folded], names by their lower case form, that is the same file
/// in [dir] as [path] although it is written in another case.
String? otherCase(String dir, String path, Map<String, String> folded) {
  final name = folded[path.toLowerCase()];
  if (name == null || name == path) return null;
  final full = p.join(dir, name);
  return FileSystemEntity.typeSync(full, followLinks: false) !=
              FileSystemEntityType.notFound &&
          FileSystemEntity.identicalSync(full, p.join(dir, path))
      ? name
      : null;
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
