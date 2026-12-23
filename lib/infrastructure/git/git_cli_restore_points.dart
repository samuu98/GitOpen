import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/stash_list.dart';
import 'package:gitopen/infrastructure/git/worktree_restorer.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:path/path.dart' as p;

const _heads = 'refs/heads/';

/// Everything one restore point compares and writes.
final class _Snapshot {
  const _Snapshot({
    required this.refs,
    required this.symbolic,
    required this.branchConfig,
    required this.stashes,
    required this.tree,
    required this.worktrees,
  });

  factory _Snapshot.fromJson(Map<String, dynamic> json) => _Snapshot(
    refs: (json['refs'] as Map).cast(),
    // Points of older versions do not have it.
    symbolic: (json['symbolic'] as Map? ?? const {}).cast(),
    branchConfig: {
      for (final MapEntry(:key, :value)
          in (json['branchConfig'] as Map<String, dynamic>).entries)
        key: [
          for (final [name, content] in (value as List).cast<List<dynamic>>())
            (name as String, content as String),
        ],
    },
    stashes: json['stashes'] == null
        ? null
        : [
            for (final [sha, message]
                in (json['stashes'] as List).cast<List<dynamic>>())
              (sha: sha as String, message: message as String),
          ],
    tree: _tree(json['tree']),
    worktrees: (json['worktrees'] as Map<String, dynamic>).map(
      (path, value) => MapEntry(path, _tree(value)),
    ),
  );

  static WorktreeSnapshot? _tree(dynamic json) => json == null
      ? null
      : WorktreeSnapshot.fromJson(json as Map<String, dynamic>);

  /// Commit of each ref, or null when it does not exist.
  final Map<String, String?> refs;

  /// The branch behind each of [refs] that is only an alias.
  final Map<String, String> symbolic;

  /// `branch.<name>.*` settings, which git removes with the branch.
  final Map<String, List<(String, String)>> branchConfig;

  /// Null when the action does not touch the stashes.
  final List<StashEntry>? stashes;

  /// The open worktree, when the action writes it.
  final WorktreeSnapshot? tree;

  /// Other worktrees by folder; null when there is none there.
  final Map<String, WorktreeSnapshot?> worktrees;

  Iterable<WorktreeSnapshot> get trees => [
    ?tree,
    ...worktrees.values.nonNulls,
  ];

  Map<String, dynamic> toJson() => {
    'refs': refs,
    'symbolic': symbolic,
    'branchConfig': {
      for (final MapEntry(:key, :value) in branchConfig.entries)
        key: [
          for (final (name, content) in value) [name, content],
        ],
    },
    'stashes': stashes == null
        ? null
        : [
            for (final entry in stashes!) [entry.sha, entry.message],
          ],
    'tree': tree?.toJson(),
    'worktrees': worktrees.map((path, tree) => MapEntry(path, tree?.toJson())),
  };
}

/// What [_Snapshot] covers, already resolved to paths.
typedef _Scope = ({
  Set<String> refs,
  bool stashes,
  String? root,
  WrittenPaths? paths,
  Set<String> uncovered,
  Set<String> worktrees,
});

/// A refusal in the app's own words.
final class _Refused implements Exception {
  const _Refused(this.message);
  final String message;
}

/// [RestorePoints] over the git CLI.
final class GitCliRestorePoints implements RestorePoints {
  GitCliRestorePoints({GitProcessRunner? runner})
    : _runner = runner ?? GitProcessRunner();

  final GitProcessRunner _runner;
  static final _random = Random();

  WorktreeSnapshotReader get _reader => WorktreeSnapshotReader(_runner);
  StashList get _stashes => StashList(_runner);

  Future<RestorePointStore> _open(RepoLocation repo) async => RestorePointStore(
    _runner,
    repo.path,
    (await _reader.gitDirs(repo.path)).common,
  );

  Future<GitResult<T>> _guard<T>(Future<T> Function() body) async {
    try {
      return GitSuccess(await body());
    } on _Refused catch (error) {
      return GitFailure(GitErrorKind.other, error.message);
    } on GitProcessException catch (error) {
      return GitFailure(
        GitResultRunner(_runner).classify(error),
        error.stderr,
        error.stderr,
      );
    } on FileSystemException catch (error) {
      return GitFailure(
        GitErrorKind.other,
        '${error.message}: ${error.path ?? ''}',
        '$error',
      );
    } on Exception catch (error) {
      return GitFailure(GitErrorKind.other, '$error', '$error');
    }
  }

  @override
  Future<GitResult<RestoreCapture>> capture(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes, {
    List<String> acceptUncovered = const [],
  }) => _guard(() async {
    final store = await _open(repo);
    final hasTree =
        writes.head ||
        writes.index != RestoreScope.none ||
        writes.files != RestoreScope.none;
    final root = hasTree ? await _reader.root(repo.path) : null;
    final paths = root == null ? null : await _reader.resolve(root, writes);
    final uncovered = {
      if (root != null) ..._reader.uncovered(root, paths!),
      for (final path in writes.worktrees)
        if (Directory(path).existsSync())
          for (final file in _reader.uncovered(
            path,
            await _reader.resolve(path, _wholeWorktree),
          ))
            p.join(path, file),
    };
    if (!acceptUncovered.toSet().containsAll(uncovered)) {
      return RestoreCapture.refused(uncovered.toList());
    }
    if (writes.worktrees.isNotEmpty) {
      final registered = await _worktrees(repo);
      for (final path in writes.worktrees) {
        if (!registered.any((tree) => _same(tree.path, path))) {
          throw _Refused('Git does not list a worktree at $path.');
        }
      }
    }
    final branch = writes.head ? (await _reader.head(root!)).branch : null;
    final id = await _save(
      repo,
      store,
      action,
      (
        refs: {...writes.refs, ?branch},
        stashes: writes.stashList,
        root: root,
        paths: paths,
        uncovered: uncovered,
        worktrees: writes.worktrees.toSet(),
      ),
      serverBranches: writes.serverBranches,
    );
    await store.log(id, action, done: false);
    return RestoreCapture.saved(id);
  });

  static const _wholeWorktree = RestoreWriteSet(
    head: true,
    index: RestoreScope.changed,
    files: RestoreScope.everything,
  );

  /// Writes a point with the state [scope] is in now. The commits go first:
  /// the private commit is what makes the point exist.
  Future<String> _save(
    RepoLocation repo,
    RestorePointStore store,
    String action,
    _Scope scope, {
    Map<String, String> serverBranches = const {},
  }) async {
    await store.create();
    final now = DateTime.now().toUtc();
    final time = now.toIso8601String().replaceAll(RegExp('[-:]'), '');
    final micros = (now.microsecondsSinceEpoch % 1000000).toString();
    final id =
        '${time.substring(0, 15)}Z-${micros.padLeft(6, '0')}'
        '${_random.nextInt(0x10000).toRadixString(16).padLeft(4, '0')}';
    final before = await _read(repo, scope, store: store);
    await store.keep(id, {
      ...before.refs.values.nonNulls,
      for (final entry in before.stashes ?? const <StashEntry>[]) entry.sha,
      for (final tree in before.trees) ...[?tree.sha, ...tree.operationCommits],
      ...serverBranches.values,
    });
    await store.write(
      id,
      summary: {
        'action': action,
        'complete': false,
        'server': serverBranches,
      },
      state: {'version': 1, 'before': before.toJson(), 'after': null},
      files: {
        for (final tree in before.trees) ...[
          for (final blob in tree.blobs) (blob, false),
          for (final state in tree.files.values)
            if (state.split(' ') case [
              SavedFile.file || SavedFile.executable,
              final sha,
            ])
              (sha, state.startsWith(SavedFile.executable)),
        ],
      },
    );
    return id;
  }

  Future<_Snapshot> _read(
    RepoLocation repo,
    _Scope scope, {
    RestorePointStore? store,
  }) async {
    final worktrees = <String, WorktreeSnapshot?>{};
    if (scope.worktrees.isNotEmpty) {
      final registered = await _worktrees(repo);
      for (final path in scope.worktrees) {
        final tree = registered.where((w) => _same(w.path, path)).firstOrNull;
        worktrees[path] = tree == null
            ? null
            : await _readWorktree(repo, tree, scope.uncovered, store);
      }
    }
    final (:commits, :symbolic) = await _refs(repo, scope.refs);
    return _Snapshot(
      refs: commits,
      symbolic: symbolic,
      branchConfig: await _branchConfig(repo, scope.refs),
      stashes: scope.stashes ? await _stashes.read(repo.path) : null,
      tree: scope.root == null
          ? null
          : await _reader.read(
              scope.root!,
              scope.paths!,
              uncovered: scope.uncovered,
              store: store,
            ),
      worktrees: worktrees,
    );
  }

  Future<List<Worktree>> _worktrees(RepoLocation repo) =>
      GitCliRefReader(_runner).getWorktrees(repo);

  Future<WorktreeSnapshot> _readWorktree(
    RepoLocation repo,
    Worktree tree,
    Set<String> uncovered,
    RestorePointStore? store,
  ) async {
    if (Directory(tree.path).existsSync()) {
      return _reader.read(
        tree.path,
        await _reader.resolve(tree.path, _wholeWorktree),
        uncovered: {
          for (final path in uncovered)
            if (p.isWithin(tree.path, path))
              p.posix.joinAll(p.split(p.relative(path, from: tree.path))) +
                  (path.endsWith('/') ? '/' : ''),
        },
        store: store,
      );
    }
    // The folder is gone, but its index can still hold staged changes.
    final common = (await _reader.gitDirs(repo.path)).common;
    final gitDir = _adminDir(common, tree.path);
    if (gitDir == null) {
      return WorktreeSnapshot(
        path: tree.path,
        gitDir: '',
        branch: tree.branch == null ? null : '$_heads${tree.branch}',
        sha: tree.headSha?.value,
      );
    }
    final empty = await Directory.systemTemp.createTemp('gitopen-missing-');
    try {
      final reader = WorktreeSnapshotReader(
        _runner,
        gitArgs: ['--git-dir=$gitDir', '--work-tree=${empty.path}'],
      );
      final status = await reader.status(empty.path, null);
      final state = await reader.read(
        empty.path,
        (
          index: {
            for (final MapEntry(:key, :value) in status.entries)
              if (value.index != '.') key,
          },
          files: const {},
          status: status,
        ),
        store: store,
      );
      return WorktreeSnapshot.fromJson({
        ...state.toJson(),
        'path': tree.path,
        'gitDir': p.relative(gitDir, from: common),
      });
    } finally {
      await empty.delete(recursive: true);
    }
  }

  /// Git's folder for the linked worktree at [path], found by the path git
  /// wrote in it.
  String? _adminDir(String common, String path) {
    final parent = Directory(p.join(common, 'worktrees'));
    if (!parent.existsSync()) return null;
    for (final dir in parent.listSync().whereType<Directory>()) {
      final folder = linkedWorktree(dir.path);
      if (folder != null && p.equals(folder, path)) return dir.path;
    }
    return null;
  }

  Future<({Map<String, String?> commits, Map<String, String> symbolic})> _refs(
    RepoLocation repo,
    Set<String> refs,
  ) async {
    if (refs.isEmpty) {
      return (
        commits: const <String, String?>{},
        symbolic: const <String, String>{},
      );
    }
    const args = [
      'for-each-ref',
      '--format=%(refname) %(objectname) %(symref)',
    ];
    final batches = pathBatches(args, refs.toList()).take(2).toList();
    final out = await _runner.run(repo.path, [
      ...args,
      if (batches.length == 1) ...batches.single,
    ]);
    final found = {
      for (final line in const LineSplitter().convert(out))
        if (line.split(' ') case [final ref, final sha, final target])
          ref: (sha: sha, target: target),
    };
    return (
      commits: {for (final ref in refs) ref: found[ref]?.sha},
      symbolic: {
        for (final ref in refs)
          if (found[ref]?.target case final target? when target.isNotEmpty)
            ref: target,
      },
    );
  }

  Future<Map<String, List<(String, String)>>> _branchConfig(
    RepoLocation repo,
    Set<String> refs,
  ) async {
    final names = {
      for (final ref in refs)
        if (ref.startsWith(_heads)) ref.substring(_heads.length),
    };
    if (names.isEmpty) return const {};
    const args = ['config', '--local', '-z', '--get-regexp', r'^branch\.'];
    final result = await _runner.capture(repo.path, args);
    // Exit 1: no such setting.
    if (result.exitCode > 1) {
      throw GitProcessException(
        args,
        result.exitCode,
        result.stderr as String,
      );
    }
    final config = <String, List<(String, String)>>{};
    for (final record in (result.stdout as String).split('\x00')) {
      final end = record.indexOf('\n');
      final key = end < 0 ? record : record.substring(0, end);
      if (!key.startsWith('branch.')) continue;
      final dot = key.lastIndexOf('.');
      if (dot <= 'branch.'.length) continue;
      final name = key.substring('branch.'.length, dot);
      if (!names.contains(name)) continue;
      config.putIfAbsent(name, () => []).add((
        key.substring(dot + 1),
        end < 0 ? 'true' : record.substring(end + 1),
      ));
    }
    return config;
  }

  @override
  Future<void> log(
    RepoLocation repo,
    String id,
    String step, {
    required bool done,
  }) async {
    final result = await _guard(
      () async => (await _open(repo)).log(id, step, done: done),
    );
    if (result case GitFailure(:final message)) {
      appLog.w('restore point $id: step not logged: $message');
    }
  }

  @override
  Future<void> complete(RepoLocation repo, String id) async {
    final result = await _guard(() async {
      final store = await _open(repo);
      await _complete(repo, store, id);
      await _prune(store, DateTime.now().subtract(restorePointLifetime));
    });
    if (result case GitFailure(:final message)) {
      appLog.w('restore point $id: final state not saved: $message');
    }
  }

  Future<_Snapshot> _complete(
    RepoLocation repo,
    RestorePointStore store,
    String id,
  ) async {
    final state = await store.read(id);
    final summary = (await store.summaries())[id]!;
    final before = _Snapshot.fromJson(state['before'] as Map<String, dynamic>);
    final after = await _read(repo, _scopeOf(before));
    await store.write(
      id,
      summary: {...summary, 'complete': true},
      state: {...state, 'after': after.toJson()},
    );
    await store.log(id, summary['action'] as String, done: true);
    return after;
  }

  /// The scope that reads again exactly what [before] holds.
  _Scope _scopeOf(_Snapshot before) => (
    refs: before.refs.keys.toSet(),
    stashes: before.stashes != null,
    root: before.tree?.path,
    paths: before.tree == null
        ? null
        : (
            index: before.tree!.index.keys.toSet(),
            files: {
              for (final MapEntry(:key, :value) in before.tree!.files.entries)
                if (value != SavedFile.uncovered &&
                    value != SavedFile.submodule)
                  key,
            },
            status: const {},
          ),
    uncovered: const {},
    worktrees: before.worktrees.keys.toSet(),
  );

  @override
  Future<GitResult<List<RestorePoint>>> list(RepoLocation repo) =>
      _guard(() async {
        final summaries = await (await _open(repo)).summaries();
        final ids = summaries.keys.toList()..sort((a, b) => b.compareTo(a));
        return [
          for (final id in ids)
            if (_time(id) case final time?)
              RestorePoint(
                id: id,
                action: summaries[id]!['action'] as String,
                createdAt: time,
                complete: summaries[id]!['complete'] as bool,
                serverBranches: (summaries[id]!['server'] as Map).cast(),
              ),
        ];
      });

  DateTime? _time(String id) => DateTime.tryParse(id.split('-').first);

  @override
  Future<GitResult<void>> prune(
    RepoLocation repo, {
    required DateTime before,
  }) => _guard(() async => _prune(await _open(repo), before));

  Future<void> _prune(RestorePointStore store, DateTime before) async =>
      store.delete({
        for (final id in await store.allIds())
          if (_time(id)?.isBefore(before) ?? false) id,
      });

  @override
  Future<GitResult<String>> restore(
    RepoLocation repo,
    String id,
  ) => _guard(() async {
    final store = await _open(repo);
    final summary = (await store.summaries())[id];
    if (summary == null) {
      throw const _Refused('This restore point no longer exists.');
    }
    final state = await store.read(id);
    if (state['after'] == null) {
      throw const _Refused(
        'The app stopped during this action, so what it left is not known. '
        'The saved data can only be brought back to a new place.',
      );
    }
    final before = _Snapshot.fromJson(state['before'] as Map<String, dynamic>);
    final after = _Snapshot.fromJson(state['after'] as Map<String, dynamic>);
    if (before.trees.any((tree) => tree.rebasing)) {
      throw const _Refused(
        'A rebase was in progress, and its state is not saved. The saved data '
        'can only be brought back to a new place.',
      );
    }
    final dirs = await _reader.gitDirs(repo.path);
    var tree = before.tree;
    if (tree != null) {
      if (p.relative(dirs.own, from: dirs.common) != tree.gitDir) {
        throw _Refused(
          'This restore point belongs to the worktree ${tree.path}.',
        );
      }
      // The repository folder can have moved since.
      tree = WorktreeSnapshot.fromJson({
        ...tree.toJson(),
        'path': await _reader.root(repo.path),
      });
    }
    final target = _Snapshot(
      refs: before.refs,
      symbolic: before.symbolic,
      branchConfig: before.branchConfig,
      stashes: before.stashes,
      tree: tree,
      worktrees: before.worktrees,
    );
    final lock = tree == null ? null : IndexLock.acquire(dirs.own);
    try {
      return await _restore(
        repo,
        store,
        summary['action'] as String,
        target,
        after,
        dirs.own,
        lock,
      );
    } finally {
      lock?.release();
    }
  });

  Future<String> _restore(
    RepoLocation repo,
    RestorePointStore store,
    String action,
    _Snapshot before,
    _Snapshot after,
    String gitDir,
    IndexLock? lock,
  ) async {
    final restorer = WorktreeRestorer(_runner, store);
    final scope = _scopeOf(before);
    final now = await _read(repo, scope);
    final changed = [
      ..._differences(after, now),
      if (before.stashes case final stashes?) ...[
        for (final entry in _missing(after.stashes!, stashes))
          if (!now.stashes!.contains(entry)) 'stash ${entry.message}',
        for (final entry in _missing(stashes, after.stashes!))
          if (now.stashes!.contains(entry) && !after.stashes!.contains(entry))
            'stash ${entry.message}',
      ],
      if (before.tree case final tree?)
        ...await restorer.blockers(tree.path, tree.files),
      ...await _worktreeBlockers(repo, restorer, before, after),
    ];
    if (changed.isNotEmpty) {
      throw _Refused(
        'Nothing was restored, because this changed after the action: '
        '${changed.toSet().join(', ')}.',
      );
    }

    final undoes = action.startsWith('Undo ')
        ? 'Redo ${action.substring(5)}'
        : action.startsWith('Redo ')
        ? 'Undo ${action.substring(5)}'
        : 'Undo $action';
    final redo = await _save(repo, store, undoes, (
      refs: scope.refs,
      stashes: scope.stashes,
      root: scope.root,
      paths: scope.root == null
          ? null
          : (
              index: scope.paths!.index,
              files: scope.paths!.files,
              status: await _reader.status(scope.root!, {
                ...scope.paths!.index,
                ...scope.paths!.files,
              }),
            ),
      uncovered: const {},
      worktrees: scope.worktrees,
    ));
    await store.log(redo, undoes, done: false);

    var current = '';
    Future<void> step(String name, Future<void> Function() body) async {
      current = name;
      await store.log(redo, name, done: false);
      await body();
      await store.log(redo, name, done: true);
    }

    try {
      if (before.tree case final tree?) {
        await step('files', () async {
          await store.returnBlobs(tree.path, tree.blobs.toSet());
          await restorer.files(tree.path, tree.files);
        });
        await step('staged changes', () async {
          await restorer.index(tree.path, gitDir, tree.index, lock!);
          if (!_equal(tree.operation, after.tree!.operation)) {
            await restorer.operation(gitDir, tree.operation);
          }
        });
      }
      for (final MapEntry(key: path, value: tree) in before.worktrees.entries) {
        if (tree == null && after.worktrees[path] != null) {
          await step('worktree $path', () => _removeWorktree(repo, path));
        } else if (tree != null && after.worktrees[path] == null) {
          await step(
            'worktree $path',
            () => _build(repo, store, restorer, tree, path),
          );
        } else if (tree != null &&
            jsonEncode(tree.files) != jsonEncode(now.worktrees[path]!.files)) {
          await step(
            'worktree $path',
            () => _install(store, restorer, tree, path),
          );
        }
      }
      await step('branches', () => _writeRefs(repo, undoes, before, after));
      for (final MapEntry(key: path, value: tree) in before.worktrees.entries) {
        final branch = tree?.branch;
        if (branch != null && after.worktrees[path]?.branch != branch) {
          await step(
            'worktree $path',
            () => _runner.run(path, ['symbolic-ref', 'HEAD', branch]),
          );
        }
      }
      if (before.stashes case final stashes?) {
        await step('stashes', () async {
          for (final entry in _missing(stashes, after.stashes!).reversed) {
            await _stashes.store(repo.path, entry);
          }
          for (final entry in _missing(after.stashes!, stashes)) {
            await _stashes.drop(repo.path, entry.sha);
          }
        });
      }
    } on Exception catch (error) {
      final reason = error is GitProcessException ? error.stderr : '$error';
      throw _Refused(
        'The restore stopped at "$current": $reason What was there before it '
        'is kept in restore point $redo.',
      );
    }
    await _complete(repo, store, redo);
    return redo;
  }

  /// Names of what differs between [after] and [now].
  List<String> _differences(_Snapshot after, _Snapshot now) {
    final a = after.tree;
    final b = now.tree;
    return [
      for (final MapEntry(key: ref, value: sha) in after.refs.entries)
        // The branch behind an alias can move: only the alias is written.
        if (after.symbolic[ref] != now.symbolic[ref] ||
            after.symbolic[ref] == null && now.refs[ref] != sha)
          ref.replaceFirst(RegExp('^refs/[^/]+/'), ''),
      if (a != null && b != null) ...[
        if (a.branch != b.branch || a.sha != b.sha) 'HEAD',
        if (b.rebasing || !_equal(a.operation, b.operation))
          'the merge or rebase in progress',
        for (final path in a.index.keys)
          if (a.index[path] != b.index[path]) 'staged $path',
        for (final path in a.files.keys)
          if (a.files[path] != b.files[path]) path,
      ],
      for (final MapEntry(key: path, value: tree) in after.worktrees.entries)
        if (jsonEncode(tree) != jsonEncode(now.worktrees[path]))
          'worktree $path',
    ];
  }

  Future<List<String>> _worktreeBlockers(
    RepoLocation repo,
    WorktreeRestorer restorer,
    _Snapshot before,
    _Snapshot after,
  ) async {
    final removed = [
      for (final MapEntry(key: path, value: tree) in before.worktrees.entries)
        if (tree != null && after.worktrees[path] == null) tree,
    ];
    if (removed.isEmpty) return const [];
    final registered = await _worktrees(repo);
    return [
      for (final tree in removed) ...[
        if (FileSystemEntity.typeSync(tree.path) !=
                FileSystemEntityType.notFound &&
            !(Directory(tree.path).existsSync() &&
                Directory(tree.path).listSync().isEmpty))
          'folder ${tree.path}'
        else
          ...await restorer.blockers(tree.path, tree.files),
        for (final other in registered)
          if (tree.branch != null && '$_heads${other.branch}' == tree.branch)
            'branch ${other.branch}, checked out in ${other.path}',
      ],
    ];
  }

  /// Creates the worktree [path] at the commit of [tree], detached, and gives
  /// it the saved state, as [WorktreeRestorer.files] says for [junctions].
  Future<void> _build(
    RepoLocation repo,
    RestorePointStore store,
    WorktreeRestorer restorer,
    WorktreeSnapshot tree,
    String path, {
    bool junctions = true,
  }) async {
    if (tree.sha case final sha?) {
      await _runner.run(repo.path, [
        'worktree',
        'add',
        '--detach',
        '--no-checkout',
        '--',
        path,
        sha,
      ]);
    } else {
      final format = await _runner.run(repo.path, [
        'rev-parse',
        '--show-object-format',
      ]);
      await _runner.run(repo.path, [
        'init',
        '-q',
        '--object-format=${format.trim()}',
        '--',
        path,
      ]);
    }
    final gitDir = (await _reader.gitDirs(path)).own;
    for (final (name, content) in [
      ('config.worktree', tree.config),
      (p.join('info', 'sparse-checkout'), tree.sparse),
    ]) {
      final file = File(p.join(gitDir, name));
      if (content != null) {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(base64Decode(content), flush: true);
      } else if (file.existsSync()) {
        await file.delete();
      }
    }
    if (tree.sha != null) await _runner.run(path, ['reset', '-q', '--hard']);
    await _install(store, restorer, tree, path, junctions: junctions);
  }

  /// Gives the worktree at [path] the files and index of [tree].
  Future<void> _install(
    RestorePointStore store,
    WorktreeRestorer restorer,
    WorktreeSnapshot tree,
    String path, {
    bool junctions = true,
  }) async {
    final gitDir = (await _reader.gitDirs(path)).own;
    final lock = IndexLock.acquire(gitDir);
    try {
      await store.returnBlobs(path, tree.blobs.toSet());
      await restorer.files(path, tree.files, junctions: junctions);
      await restorer.index(path, gitDir, tree.index, lock);
    } finally {
      lock.release();
    }
    await restorer.operation(gitDir, tree.operation);
  }

  /// Undoes [_build]; its state was compared and saved just before.
  Future<void> _removeWorktree(RepoLocation repo, String path) =>
      _runner.run(repo.path, ['worktree', 'remove', '--force', '--', path]);

  /// Moves every ref in one transaction, then the aliases, and HEAD when it was
  /// on another branch: git 2.38 has no symbolic refs in transactions.
  Future<void> _writeRefs(
    RepoLocation repo,
    String message,
    _Snapshot before,
    _Snapshot after,
  ) async {
    final from = after.tree;
    final to = before.tree;
    final lines = [
      for (final MapEntry(key: ref, value: sha) in before.refs.entries)
        if (before.symbolic[ref] == after.symbolic[ref]) ...[
          if (after.refs[ref] != sha)
            sha == null
                ? 'delete $ref ${after.refs[ref]}'
                : after.refs[ref] == null
                ? 'create $ref $sha'
                : 'update $ref $sha ${after.refs[ref]}',
        ] else if (before.symbolic[ref] == null) ...[
          'option no-deref',
          if (sha == null) 'delete $ref' else 'update $ref $sha',
        ],
      if (to != null && to.branch == null && from!.branch == null)
        if (to.sha != from.sha) ...[
          'option no-deref',
          'update HEAD ${to.sha} ${from.sha}',
        ],
    ];
    if (lines.isNotEmpty) {
      await _runner.runWithStdin(
        repo.path,
        ['update-ref', '-m', 'gitopen: $message', '--stdin'],
        lines.map((line) => '$line\n').join(),
      );
    }
    for (final MapEntry(key: ref, value: target) in before.symbolic.entries) {
      if (after.symbolic[ref] == target) continue;
      await _runner.run(repo.path, [
        'symbolic-ref',
        '-m',
        'gitopen: $message',
        ref,
        target,
      ]);
    }
    if (to != null && to.branch != from!.branch) {
      await _runner.run(
        repo.path,
        to.branch == null
            ? ['update-ref', '--no-deref', 'HEAD', to.sha!]
            : ['symbolic-ref', '-m', 'gitopen: $message', 'HEAD', to.branch!],
      );
    }
    for (final ref in before.refs.keys) {
      if (!ref.startsWith(_heads)) continue;
      final name = ref.substring(_heads.length);
      if (before.refs[ref] == null && after.refs[ref] != null) {
        await removeBranchConfig(_runner, repo, name);
      } else if (before.refs[ref] != null && after.refs[ref] == null) {
        await removeBranchConfig(_runner, repo, name);
        for (final (key, value)
            in before.branchConfig[name] ?? const <(String, String)>[]) {
          await _runner.run(repo.path, [
            'config',
            '--local',
            '--add',
            'branch.$name.$key',
            value,
          ]);
        }
      }
    }
  }

  /// Entries of [from] that [other] lacks, counting repeated ones.
  List<StashEntry> _missing(List<StashEntry> from, List<StashEntry> other) {
    final rest = [...other];
    return [
      for (final entry in from)
        if (!rest.remove(entry)) entry,
    ];
  }

  @override
  Future<GitResult<RecoveredData>> recover(
    RepoLocation repo,
    String id,
    String folder,
  ) => _guard(() async {
    final store = await _open(repo);
    final summary = (await store.summaries())[id];
    if (summary == null) {
      throw const _Refused('This restore point no longer exists.');
    }
    if (FileSystemEntity.typeSync(folder) != FileSystemEntityType.notFound) {
      throw _Refused('The folder $folder already exists.');
    }
    final state = await store.read(id);
    final before = _Snapshot.fromJson(state['before'] as Map<String, dynamic>);
    final head = before.tree;
    final names = await _freeBranchFolder(repo, 'recovered/$id');
    final branches = {
      for (final MapEntry(key: ref, value: sha) in before.refs.entries)
        '$names/${ref.substring('refs/'.length)}': ?sha,
      if (head != null && head.branch == null) '$names/head': head.sha!,
      for (final MapEntry(key: ref, value: sha)
          in (summary['server'] as Map).cast<String, String>().entries)
        '$names/server/$ref': sha,
    };
    final stashes = before.stashes == null
        ? const <StashEntry>[]
        : _missing(before.stashes!, await _stashes.read(repo.path));
    final trees = [
      if ((head?.index.isNotEmpty ?? false) ||
          (head?.files.isNotEmpty ?? false))
        head!,
      ...before.worktrees.values.nonNulls,
    ];
    final restorer = WorktreeRestorer(_runner, store);
    final built = <String>[];
    // The folder can fail halfway, so it comes first: after a failure nothing
    // is left, and the same folder can be chosen again.
    try {
      for (final (i, tree) in trees.indexed) {
        final path = trees.length == 1
            ? folder
            : p.join(folder, '${i + 1}-${p.basename(tree.path)}');
        built.add(path);
        await _build(
          repo,
          store,
          restorer,
          tree,
          path,
          junctions: false,
        );
      }
      if (branches.isNotEmpty) {
        await _runner.runWithStdin(
          repo.path,
          ['update-ref', '--stdin'],
          [
            for (final MapEntry(key: name, value: sha) in branches.entries)
              'create $_heads$name $sha\n',
          ].join(),
        );
      }
    } on Object {
      await _removeCopies(repo, built, folder);
      rethrow;
    }
    for (final entry in stashes.reversed) {
      await _stashes.store(repo.path, entry);
    }
    return RecoveredData(
      branches: branches.keys.toList(),
      folder: trees.isEmpty ? null : folder,
      stashes: stashes.length,
    );
  });

  /// [name], or the first `name-2`, `name-3`… that holds no branch: a point
  /// can be copied more than once.
  Future<String> _freeBranchFolder(RepoLocation repo, String name) async {
    for (var n = 1; ; n++) {
      final folder = n == 1 ? name : '$name-$n';
      final taken = await _runner.run(repo.path, [
        'for-each-ref',
        '--count=1',
        '$_heads$folder',
      ]);
      if (taken.isEmpty) return folder;
    }
  }

  /// Removes the worktrees [built] in [folder], which this copy created.
  Future<void> _removeCopies(
    RepoLocation repo,
    List<String> built,
    String folder,
  ) async {
    for (final path in built) {
      await _runner.capture(repo.path, [
        'worktree',
        'remove',
        '--force',
        '--',
        path,
      ]);
    }
    try {
      final dir = Directory(folder);
      if (dir.existsSync()) await dir.delete(recursive: true);
    } on FileSystemException {
      // The reason the copy failed says more.
    }
  }

  bool _equal(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  bool _same(String a, String b) => p.equals(p.normalize(a), p.normalize(b));
}

/// Removes the settings of a deleted branch, as `git branch -D` does.
Future<void> removeBranchConfig(
  GitProcessRunner runner,
  RepoLocation repo,
  String branch,
) => runner.capture(repo.path, [
  'config',
  '--local',
  '--remove-section',
  'branch.$branch',
]);
