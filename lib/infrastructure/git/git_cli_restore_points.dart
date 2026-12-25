import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_stacks.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:gitopen/infrastructure/git/stash_list.dart';
import 'package:gitopen/infrastructure/git/waiting_point.dart';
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
    this.tags = const {},
    this.others = const {},
    this.held = const {},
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
    others: (json['others'] as Map? ?? const {}).cast(),
    held: (json['held'] as Map? ?? const {}).cast(),
  );

  static WorktreeSnapshot? _tree(dynamic json) => json == null
      ? null
      : WorktreeSnapshot.fromJson(json as Map<String, dynamic>);

  /// Commit of each ref, or null when it does not exist.
  final Map<String, String?> refs;

  /// The branch behind each of [refs] that is only an alias.
  final Map<String, String> symbolic;

  /// `branch.<name>.*` settings, which git removes with the branch. One that is
  /// not in [refs] is here even without any: the action changes only these.
  final Map<String, List<(String, String)>> branchConfig;

  /// Null when the action does not touch the stashes.
  final List<StashEntry>? stashes;

  /// The open worktree, when the action writes it.
  final WorktreeSnapshot? tree;

  /// Other worktrees by folder; null when there is none there.
  final Map<String, WorktreeSnapshot?> worktrees;

  /// Those of [refs] that hold an annotated tag, not a commit.
  final Set<String> tags;

  /// Before a rebase, the commits of the local branches not in [refs]. Those it
  /// moves become part of [refs] when it ends.
  final Map<String, String> others;

  /// The files outside of [tree] with changes of the person when the action
  /// stopped at a conflict. Those that end up in its commit become part of it.
  final Map<String, String> held;

  /// The branches of which only the settings count.
  Iterable<String> get settingsOnly => branchConfig.keys
      .map((name) => '$_heads$name')
      .where((ref) => !refs.containsKey(ref));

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
    if (others.isNotEmpty) 'others': others,
    if (held.isNotEmpty) 'held': held,
  };
}

/// What [_Snapshot] covers, already resolved to paths.
typedef _Scope = ({
  Set<String> refs,
  Set<String> settings,
  bool stashes,
  String? root,
  WrittenPaths? paths,
  Set<String> uncovered,
  Set<String> worktrees,
});

/// What a ref holds: the name and type of the object, and the ref it is only
/// an alias of, or nothing.
typedef _Ref = ({String sha, String type, String target});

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

  /// The git folder of each repository, by path.
  final _common = <String, String>{};

  /// The points of refs alone whose action is over and does not wait for their
  /// last write. Whoever reads the points does, in [_store].
  final _finishing = <String, Future<void>>{};

  /// The points between their action's start and end, which need not be read
  /// back from the disk. Those of actions that lose nothing are not even saved
  /// until then.
  final _open =
      <
        String,
        ({_Snapshot before, Map<String, dynamic> summary, bool saved})
      >{};

  WorktreeSnapshotReader get _reader => WorktreeSnapshotReader(_runner);
  GitResultRunner get _git => GitResultRunner(_runner);
  StashList get _stashes => StashList(_runner);

  Future<RestorePointStore> _store(RepoLocation repo) async {
    await Future.wait(_finishing.values.toList());
    var common = _common[repo.path];
    if (common == null || !File(p.join(common, 'HEAD')).existsSync()) {
      common = (await _reader.gitDirs(repo.path)).common;
      _common[repo.path] = common;
    }
    return RestorePointStore(_runner, repo.path, common);
  }

  /// Runs [body], whose commands are not those of the action on record.
  Future<GitResult<T>> _guard<T>(Future<T> Function() body) async {
    try {
      return GitSuccess(await ActionRecord.unrecorded(body));
    } on _Refused catch (error) {
      return GitFailure(GitErrorKind.other, error.message);
    } on GitProcessException catch (error) {
      return GitFailure(
        _git.classify(error),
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
  }) {
    ActionRecord.current?.action ??= action;
    return _guard(() => _capture(repo, action, writes, acceptUncovered));
  }

  Future<RestoreCapture> _capture(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes,
    List<String> acceptUncovered,
  ) async {
    final mayMoveHead = writes.head || writes.headOnRefs;
    final needsTree =
        writes.index != RestoreScope.none || writes.files != RestoreScope.none;
    // Which refs are needed can depend on where HEAD is, so they are read at
    // the same time as that.
    final found = _listRefs(repo, {...writes.refs, if (mayMoveHead) _heads});
    final settings =
        mayMoveHead ||
            writes.settings.isNotEmpty ||
            writes.refs.any((ref) => ref.startsWith(_heads))
        ? _settings(repo)
        : Future.value(const <(String, String, String)>[]);
    // Whoever awaits them first gets the error.
    found.ignore();
    settings.ignore();
    final place = mayMoveHead || needsTree
        ? await _reader.place(repo.path)
        : null;
    if (place != null) _common[repo.path] = place.common;
    final store = await _store(repo);
    final head =
        writes.head ||
        writes.headOnRefs &&
            (place == null || writes.refs.contains(place.branch));
    final root = head || needsTree
        ? place?.root ?? await _reader.root(repo.path)
        : null;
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
        if (!registered.any((tree) => _samePath(tree.path, path))) {
          throw _Refused('Git does not list a worktree at $path.');
        }
      }
    }
    final branch = !head
        ? null
        : place == null
        ? (await _reader.head(root!)).branch
        : place.branch;
    final id = await _save(
      repo,
      store,
      action,
      (
        refs: {...writes.refs, ?branch},
        settings: writes.settings,
        stashes: writes.stashList,
        root: root,
        paths: paths,
        uncovered: uncovered,
        worktrees: writes.worktrees.toSet(),
      ),
      losesNothing: writes.losesNothing,
      rebase: writes.rebase,
      serverBranches: writes.serverBranches,
      found: await found,
      settings: await settings,
    );
    return RestoreCapture.saved(id);
  }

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
    bool losesNothing = false,
    bool rebase = false,
    Map<String, String> serverBranches = const {},
    Map<String, _Ref>? found,
    List<(String, String, String)>? settings,
  }) async {
    await store.create();
    final now = DateTime.now().toUtc();
    final time = now.toIso8601String().replaceAll(RegExp('[-:]'), '');
    final micros = (now.microsecondsSinceEpoch % 1000000).toString();
    final id =
        '${time.substring(0, 15)}Z-${micros.padLeft(6, '0')}'
        '${_random.nextInt(0x10000).toRadixString(16).padLeft(4, '0')}';
    final before = await _read(
      repo,
      scope,
      store: store,
      found: found,
      settings: settings,
      rebase: rebase,
    );
    final summary = {
      'action': action,
      'complete': false,
      'server': serverBranches,
    };
    // Files and an operation under way are saved before anything writes.
    final saved = !losesNothing || before.trees.isNotEmpty;
    if (saved) {
      // A point needs both, so it does not exist before the second is there.
      await Future.wait([
        _keep(store, id, before, serverBranches.values),
        store.write(
          id,
          summary: summary,
          state: {'version': 1, 'before': before.toJson(), 'after': null},
          files: _savedFiles(before),
        ),
      ]);
      await store.log(id, action, done: false);
    }
    _open[id] = (before: before, summary: summary, saved: saved);
    return id;
  }

  /// Keeps what the point [id] of [before] needs from the user's repository.
  Future<void> _keep(
    RestorePointStore store,
    String id,
    _Snapshot before, [
    Iterable<String> more = const [],
  ]) => store.keep(
    id,
    {
      for (final MapEntry(key: ref, value: sha) in before.refs.entries)
        if (!before.tags.contains(ref)) ?sha,
      for (final entry in before.stashes ?? const <StashEntry>[]) entry.sha,
      for (final tree in before.trees) ...[
        ?tree.sha,
        ...tree.operationCommits,
      ],
      ...more,
    },
    tags: {for (final ref in before.tags) before.refs[ref]!},
  );

  /// The contents point [before] holds, and whether each is executable.
  Set<(String, bool)> _savedFiles(_Snapshot before) => {
    for (final tree in before.trees)
      for (final blob in tree.blobs) (blob, false),
    for (final state in [
      for (final tree in before.trees) ...tree.files.values,
      ...before.held.values,
    ])
      if (state.split(' ') case [
        SavedFile.file || SavedFile.executable,
        final sha,
        ...,
      ])
        (sha, state.startsWith(SavedFile.executable)),
  };

  Future<_Snapshot> _read(
    RepoLocation repo,
    _Scope scope, {
    RestorePointStore? store,
    FutureOr<Map<String, _Ref>>? found,
    List<(String, String, String)>? settings,
    bool rebase = false,
  }) async {
    final (refs, config, stashes, tree) = await _together(
      found == null ? _listRefs(repo, scope.refs) : Future.value(found),
      settings == null &&
              (scope.settings.isNotEmpty ||
                  scope.refs.any((ref) => ref.startsWith(_heads)))
          ? _settings(repo)
          : Future.value(settings ?? const <(String, String, String)>[]),
      scope.stashes
          ? _stashes.read(repo.path)
          : Future<List<StashEntry>?>.value(),
      scope.root == null
          ? Future<WorktreeSnapshot?>.value()
          : _reader.read(
              scope.root!,
              scope.paths!,
              uncovered: scope.uncovered,
              store: store,
            ),
    );
    final worktrees = <String, WorktreeSnapshot?>{};
    if (scope.worktrees.isNotEmpty) {
      final registered = await _worktrees(repo);
      for (final path in scope.worktrees) {
        final tree = registered
            .where((w) => _samePath(w.path, path))
            .firstOrNull;
        worktrees[path] = tree == null
            ? null
            : await _readWorktree(repo, tree, scope.uncovered, store);
      }
    }
    return _Snapshot(
      refs: {for (final ref in scope.refs) ref: refs[ref]?.sha},
      symbolic: {
        for (final ref in scope.refs)
          if (refs[ref]?.target case final target? when target.isNotEmpty)
            ref: target,
      },
      branchConfig: _branchConfig(config, scope.refs, scope.settings),
      stashes: stashes,
      tree: tree,
      worktrees: worktrees,
      tags: {
        for (final ref in scope.refs)
          if (refs[ref]?.type == 'tag') ref,
      },
      others: {
        if (rebase)
          for (final MapEntry(key: ref, value: held) in refs.entries)
            if (ref.startsWith(_heads) &&
                held.target.isEmpty &&
                !scope.refs.contains(ref))
              ref: held.sha,
      },
    );
  }

  /// Waits for all four, and throws the first error of any.
  Future<(A, B, C, D)> _together<A, B, C, D>(
    Future<A> a,
    Future<B> b,
    Future<C> c,
    Future<D> d,
  ) async {
    await Future.wait([a, b, c, d]);
    return (await a, await b, await c, await d);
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

  /// The [refs] that exist; one that ends with a slash stands for those in it.
  Future<Map<String, _Ref>> _listRefs(
    RepoLocation repo,
    Set<String> refs,
  ) async {
    if (refs.isEmpty) return const {};
    const args = [
      'for-each-ref',
      '--format=%(refname) %(objectname) %(objecttype) %(symref)',
    ];
    final batches = pathBatches(args, refs.toList()).take(2).toList();
    final out = await _runner.run(repo.path, [
      ...args,
      if (batches.length == 1) ...batches.single,
    ]);
    return {
      for (final line in const LineSplitter().convert(out))
        if (line.split(' ') case [final ref, final sha, final type, final to])
          ref: (sha: sha, type: type, target: to),
    };
  }

  /// Every `branch.<name>.<key>` setting of the repository, with its value.
  Future<List<(String, String, String)>> _settings(RepoLocation repo) async {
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
    final settings = <(String, String, String)>[];
    for (final record in (result.stdout as String).split('\x00')) {
      final end = record.indexOf('\n');
      final key = end < 0 ? record : record.substring(0, end);
      if (!key.startsWith('branch.')) continue;
      final dot = key.lastIndexOf('.');
      if (dot <= 'branch.'.length) continue;
      settings.add((
        key.substring('branch.'.length, dot),
        key.substring(dot + 1),
        end < 0 ? 'true' : record.substring(end + 1),
      ));
    }
    return settings;
  }

  /// The [settings] of the branches in [refs], and of those in [only] even when
  /// there are none.
  Map<String, List<(String, String)>> _branchConfig(
    List<(String, String, String)> settings,
    Set<String> refs, [
    Set<String> only = const {},
  ]) {
    final config = <String, List<(String, String)>>{
      for (final ref in only) ref.substring(_heads.length): [],
    };
    for (final (name, key, value) in settings) {
      final ref = '$_heads$name';
      if (!refs.contains(ref) && !only.contains(ref)) continue;
      config.putIfAbsent(name, () => []).add((key, value));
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
      () async => (await _store(repo)).log(id, step, done: done),
    );
    if (result case GitFailure(:final message)) {
      appLog.w('restore point $id: step not logged: $message');
    }
  }

  @override
  Future<void> complete(RepoLocation repo, String id) async {
    final result = await _guard(() async {
      final store = await _store(repo);
      if (await _hold(repo, store, id)) return false;
      final changed = await _complete(repo, store, id, noteConflict: true);
      final oldest = DateTime.now().subtract(restorePointLifetime);
      if (store.ids()?.any((id) => _time(id)?.isBefore(oldest) ?? false) ??
          true) {
        await _prune(store, oldest);
      }
      unawaited(
        store.joinPacks().onError<Exception>(
          (error, _) => appLog.w('restore points not repacked: $error'),
        ),
      );
      return changed;
    });
    switch (result) {
      case GitFailure(:final message):
        appLog.w('restore point $id: final state not saved: $message');
      case GitSuccess(value: true):
        ActionRecord.current?.point = id;
      case GitSuccess():
        break;
    }
  }

  /// Leaves the point [id] open when its action stopped at something the person
  /// has to solve, and notes it with the operation.
  Future<bool> _hold(
    RepoLocation repo,
    RestorePointStore store,
    String id,
  ) async {
    final open = _open[id];
    final tree = open?.before.tree;
    if (tree == null ||
        tree.rebasing ||
        tree.operation.keys.any(WaitingPoint.heads.contains)) {
      return false;
    }
    final own = p.normalize(p.join(_common[repo.path]!, tree.gitDir));
    final rebase = rebaseFolder(own);
    final operation = WaitingPoint.operationHead(own);
    if (rebase != null) {
      if (RebaseNotes.of(own)?.point == null) RebaseNotes.keepPoint(rebase, id);
    } else if (operation == null ||
        // A merge that was only asked not to commit.
        operation.startsWith('MERGE_HEAD') &&
            (await _git.listUnmergedPaths(repo)).isEmpty) {
      return false;
    } else {
      WaitingPoint(
        point: id,
        head: (await _reader.head(tree.path)).sha,
        operation: operation,
      ).write(own, WaitingPoint.file);
    }
    final all = await _reader.resolve(tree.path, _wholeWorktree);
    // What is staged comes from the action: it does not start next to that.
    final files = {
      for (final path in all.files)
        if (!tree.files.containsKey(path) &&
            const ['.', '?'].contains(all.status[path]?.index))
          path,
    };
    final paths = (index: <String>{}, files: files, status: all.status);
    final held = files.isEmpty
        ? null
        : await _reader.read(
            tree.path,
            paths,
            uncovered: _reader.uncovered(tree.path, paths).toSet(),
            store: store,
          );
    final before = _Snapshot.fromJson({
      ...open!.before.toJson(),
      'held': {
        for (final MapEntry(key: path, value: state)
            in (held?.files ?? const <String, String>{}).entries)
          if (state != SavedFile.uncovered && state != SavedFile.submodule)
            path: state,
      },
    });
    await store.write(
      id,
      summary: open.summary,
      state: {'version': 1, 'before': before.toJson(), 'after': null},
      files: _savedFiles(before),
    );
    _open.remove(id);
    return true;
  }

  @override
  Future<RestorePoint?> waiting(RepoLocation repo) async {
    final result = await _guard(() async {
      final own = (await _reader.gitDirs(repo.path)).own;
      final head = (await _reader.head(repo.path)).sha;
      final id =
          WaitingPoint.current(own, head)?.point ??
          stackPoint(own) ??
          RebaseNotes.of(own)?.point;
      final summary = id == null
          ? null
          : (await (await _store(repo)).summaries())[id];
      return summary == null ? null : _point(id!, summary);
    });
    return switch (result) {
      GitSuccess(:final value) => value,
      GitFailure() => null,
    };
  }

  @override
  Future<void> settle(RepoLocation repo, {bool stepped = false}) async {
    final result = await _guard(() async {
      final own = (await _reader.gitDirs(repo.path)).own;
      final store = await _store(repo);
      final summaries = await store.summaries();
      final over = <String>[];
      if (WaitingPoint.read(own, WaitingPoint.file) case final noted?
          when stepped && !WaitingPoint.inProgress(own)) {
        WaitingPoint.delete(own, WaitingPoint.file);
        over.add(noted.point);
      } else {
        WaitingPoint.current(own, (await _reader.head(repo.path)).sha);
      }
      if (WaitingPoint.read(own, WaitingPoint.stashFile) case final noted?
          when (await _git.listUnmergedPaths(repo)).isEmpty) {
        if (summaries.containsKey(noted.point) &&
            await _isStillStash(repo, store, own, noted)) {
          over.add(noted.point);
        }
        WaitingPoint.delete(own, WaitingPoint.stashFile);
      }
      return over.where(summaries.containsKey).toList();
    });
    switch (result) {
      case GitFailure(:final message):
        appLog.w('the point that waits is not completed: $message');
      case GitSuccess(value: final over):
        for (final id in over) {
          await complete(repo, id);
        }
    }
  }

  /// Whether the conflicts there are, and those solved since, are the ones the
  /// stash [noted] left, on the same commit and with nothing else in progress.
  Future<bool> _isStillStash(
    RepoLocation repo,
    RestorePointStore store,
    String own,
    WaitingPoint noted,
  ) async {
    if (WaitingPoint.inProgress(own) ||
        noted.head != (await _reader.head(repo.path)).sha) {
      return false;
    }
    final after = (await store.read(noted.point))['after'];
    if (after == null) return false;
    final left = {
      for (final MapEntry(key: path, value: entry) in _Snapshot.fromJson(
        after as Map<String, dynamic>,
      ).tree!.index.entries)
        if (_inConflict(entry)) path: entry,
    };
    final root = await _reader.root(repo.path);
    final now = await _reader.stages(root);
    final solved = await _reader.stages(root, solved: true);
    return now.keys.every(left.containsKey) &&
        left.entries.every((e) => (now[e.key] ?? solved[e.key]) == e.value);
  }

  @override
  Future<void> keepBytes(RepoLocation repo, String id) async {
    final result = await _guard(() async {
      final store = await _store(repo);
      final before =
          _open[id]?.before ??
          _Snapshot.fromJson(
            (await store.read(id))['before'] as Map<String, dynamic>,
          );
      final saved = before.tree;
      if (saved == null) return;
      final now = (await _read(repo, _scopeOf(before))).tree!;
      final changed = {
        for (final MapEntry(key: path, value: state) in saved.files.entries)
          if (_bytes(state) case final bytes?
              when saved.index[path] == now.index[path] &&
                  !SavedFile.isStill(state, now.files[path]))
            path: bytes,
      };
      if (changed.isEmpty) return;
      final temporary = await store.temporary();
      final same = <String, String>{};
      try {
        final extracted = await store.extract(
          changed.values.toSet(),
          temporary,
        );
        for (final MapEntry(key: path, value: bytes) in changed.entries) {
          final untracked = (saved.index[path] ?? '').isEmpty;
          final there = _bytes(now.files[path]!) != null;
          if (now.files[path] == SavedFile.absent && untracked ||
              there && await _isSame(now.path, path, extracted[bytes]!)) {
            same[path] = saved.files[path]!;
          }
        }
      } finally {
        await temporary.delete(recursive: true);
      }
      if (same.isEmpty) return;
      await WorktreeRestorer(_runner, store).files(now.path, same);
      // Exits 1 when a file differs, which unstaged changes do.
      await _runner.capture(now.path, ['update-index', '-q', '--refresh']);
    });
    if (result case GitFailure(:final message)) {
      appLog.w('restore point $id: bytes not written back: $message');
    }
  }

  /// The bytes of a file in [state], or null when it is not a file.
  (String, bool)? _bytes(String state) => switch (state.split(' ')) {
    [SavedFile.file, final sha, ...] => (sha, false),
    [SavedFile.executable, final sha, ...] => (sha, true),
    _ => null,
  };

  /// Whether [copy] is for git what the file at [path] of [dir] holds.
  Future<bool> _isSame(String dir, String path, String copy) async {
    final names = const LineSplitter().convert(
      await _runner.run(dir, [
        'hash-object',
        '--path=$path',
        '--',
        copy,
        p.join(dir, path),
      ]),
    );
    return names.toSet().length == 1;
  }

  @override
  Future<GitResult<void>> takeBack(RepoLocation repo, String id) =>
      _guard(() async {
        final store = await _store(repo);
        if (await _complete(repo, store, id)) {
          await _restoreIn(repo, id, null);
        } else {
          await store.delete({id});
        }
      });

  /// Writes what the action of point [id] left, and returns whether it changed
  /// anything. [stored] are the stashes an undo brought back. With
  /// [noteConflict] a stash in conflict is noted, to complete it again once it
  /// is solved.
  Future<bool> _complete(
    RepoLocation repo,
    RestorePointStore store,
    String id, {
    List<StashEntry>? stored,
    bool noteConflict = false,
  }) async {
    final open = _open.remove(id);
    final summary = open?.summary ?? (await store.summaries())[id]!;
    final saved =
        open?.before ??
        _Snapshot.fromJson(
          (await store.read(id))['before'] as Map<String, dynamic>,
        );
    final kept = open?.saved ?? true;
    final scope = _scopeOf(saved);
    final found = _listRefs(repo, {
      ...scope.refs,
      if (saved.others.isNotEmpty) _heads,
    });
    var (after, _) = await (
      _read(repo, scope, found: found),
      kept ? Future<void>.value() : _keep(store, id, saved),
    ).wait;
    final before = await _withRebased(
      repo,
      await _withMoved(saved, after),
      saved.others,
      await found,
    );
    if (before != saved) after = await _read(repo, _scopeOf(before));
    if (after.tree case final tree?
        when noteConflict &&
            !_conflicted(saved.tree!) &&
            _conflicted(tree) &&
            !tree.operation.keys.any(WaitingPoint.heads.contains) &&
            !tree.rebasing) {
      WaitingPoint(point: id, head: tree.sha).write(
        p.normalize(p.join(_common[repo.path]!, tree.gitDir)),
        WaitingPoint.stashFile,
      );
    }
    final changed = await _changed(before, after);
    if (!kept && !changed) {
      await store.delete({id});
      return false;
    }
    Future<void> finish() async {
      await store.write(
        id,
        summary: {...summary, 'complete': true},
        state: {
          'version': 1,
          'before': before.toJson()
            ..remove('others')
            ..remove('held'),
          'after': after.toJson(),
          if (stored != null) 'stored': [for (final entry in stored) entry.sha],
        },
        files: _savedFiles(before).isEmpty ? const {} : null,
      );
      await store.log(id, summary['action'] as String, done: true);
    }

    if (before.trees.isNotEmpty) {
      await finish();
    } else {
      final finishing = finish().onError<Exception>(
        (error, _) =>
            appLog.w('restore point $id: final state not saved: $error'),
      );
      _finishing[id] = finishing;
      unawaited(finishing.whenComplete(() => _finishing.remove(id)));
    }
    return changed;
  }

  static bool _conflicted(WorktreeSnapshot tree) =>
      tree.index.values.any(_inConflict);

  static bool _inConflict(String entry) =>
      RegExp(r' [1-3]$', multiLine: true).hasMatch(entry);

  /// [before] with the paths the action wrote that were not foreseen, such as a
  /// new file git put in a folder that was renamed. They were as in the commit
  /// of [before], because git does not write over anything else, or as the
  /// person had them when it stopped.
  Future<_Snapshot> _withMoved(_Snapshot before, _Snapshot after) async {
    final from = before.tree;
    final to = after.tree;
    if (from == null || from.files.isEmpty) return before;
    if (from.sha == null || to?.sha == null || from.sha == to!.sha) {
      return before;
    }
    final moved = {
      for (final MapEntry(key: path, :value) in (await _reader.moved(
        from.path,
        from.sha!,
        to.sha!,
      )).entries)
        if (!from.files.containsKey(path)) path: value,
    };
    if (moved.isEmpty) return before;
    return _Snapshot(
      refs: before.refs,
      symbolic: before.symbolic,
      branchConfig: before.branchConfig,
      stashes: before.stashes,
      worktrees: before.worktrees,
      tree: WorktreeSnapshot.fromJson({
        ...from.toJson(),
        'index': {
          ...from.index,
          for (final MapEntry(key: path, value: entry) in moved.entries)
            path: entry == null ? '' : '$entry 0\n',
        },
        'files': {
          ...from.files,
          for (final MapEntry(key: path, value: entry) in moved.entries)
            path:
                before.held[path] ??
                (entry == null
                    ? SavedFile.absent
                    : '${SavedFile.clean} $entry'),
        },
      }),
    );
  }

  /// [before] with those of the [others] that the rebase moved too, and that
  /// are still where it put them in [found].
  Future<_Snapshot> _withRebased(
    RepoLocation repo,
    _Snapshot before,
    Map<String, String> others,
    Map<String, _Ref> found,
  ) async {
    final moved = <String, String>{};
    for (final MapEntry(key: ref, value: sha) in others.entries) {
      final now = found[ref];
      if (now == null || now.sha == sha) continue;
      final last = await _runner.capture(repo.path, [
        'log',
        '-g',
        '-1',
        '--no-show-signature',
        '--format=%gs',
        ref,
        '--',
      ]);
      // What git writes for `rebase.updateRefs`, and for nothing else.
      if ((last.stdout as String).trim() == 'rewritten during rebase') {
        moved[ref] = sha;
      }
    }
    if (moved.isEmpty) return before;
    return _Snapshot(
      refs: {...before.refs, ...moved},
      symbolic: before.symbolic,
      // A rebase leaves the settings alone.
      branchConfig: {
        ...before.branchConfig,
        ..._branchConfig(await _settings(repo), moved.keys.toSet()),
      },
      stashes: before.stashes,
      tree: before.tree,
      worktrees: before.worktrees,
    );
  }

  Future<bool> _changed(_Snapshot before, _Snapshot after) async {
    final a = before.tree;
    final b = after.tree;
    if (!const MapEquality<String, String?>().equals(before.refs, after.refs) ||
        !_equal(before.symbolic, after.symbolic) ||
        !const DeepCollectionEquality().equals(
          before.branchConfig,
          after.branchConfig,
        ) ||
        !const ListEquality<StashEntry>().equals(
          before.stashes,
          after.stashes,
        ) ||
        jsonEncode(before.worktrees.map(_withoutBlobs)) !=
            jsonEncode(after.worktrees.map(_withoutBlobs))) {
      return true;
    }
    if (a == null || b == null) return false;
    if (a.branch != b.branch ||
        a.sha != b.sha ||
        !_equal(a.gitOperation, b.gitOperation) ||
        !_equal(a.index, b.index)) {
      return true;
    }
    final clean = <String>{};
    for (final MapEntry(key: path, value: state) in a.files.entries) {
      if (state.startsWith('${SavedFile.clean} ')) {
        clean.add(path);
      } else if (state != SavedFile.uncovered &&
          state != SavedFile.submodule &&
          state != b.files[path]) {
        return true;
      }
    }
    if (clean.isEmpty) return false;
    final now = await _reader.status(a.path, clean);
    return clean.any((path) => now[path]?.modified ?? false);
  }

  MapEntry<String, Object?> _withoutBlobs(
    String path,
    WorktreeSnapshot? tree,
  ) => MapEntry(
    path,
    tree == null
        ? null
        : ({...tree.toJson(), 'operation': tree.gitOperation}..remove('blobs')),
  );

  /// The scope that reads again exactly what [before] holds.
  _Scope _scopeOf(_Snapshot before) => (
    refs: before.refs.keys.toSet(),
    settings: before.settingsOnly.toSet(),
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
        final summaries = await (await _store(repo)).summaries();
        final ids = summaries.keys.toList()..sort((a, b) => b.compareTo(a));
        return [
          for (final id in ids) ?_point(id, summaries[id]!),
        ];
      });

  RestorePoint? _point(String id, Map<String, dynamic> summary) =>
      switch (_time(id)) {
        null => null,
        final time => RestorePoint(
          id: id,
          action: summary['action'] as String,
          createdAt: time,
          complete: summary['complete'] as bool,
          serverBranches: (summary['server'] as Map).cast(),
        ),
      };

  DateTime? _time(String id) {
    final [second, ...rest] = id.split('-');
    final micros = RegExp(r'^\d{6}').stringMatch(rest.firstOrNull ?? '');
    return DateTime.tryParse(
      second,
    )?.add(Duration(microseconds: int.parse(micros ?? '0')));
  }

  @override
  Future<GitResult<void>> prune(
    RepoLocation repo, {
    required DateTime before,
  }) => _guard(() async => _prune(await _store(repo), before));

  Future<void> _prune(RestorePointStore store, DateTime before) async =>
      store.delete({
        for (final id in await store.allIds())
          if (_time(id)?.isBefore(before) ?? false) id,
      });

  @override
  Future<GitResult<UndoPlan>> plan(RepoLocation repo, String id) => _guard(
    () async {
      final store = await _store(repo);
      final summary = (await store.summaries())[id];
      if (summary == null) {
        throw const _Refused('This restore point no longer exists.');
      }
      final action = summary['action'] as String;
      final servers = (summary['server'] as Map).cast<String, String>();
      final state = await store.read(id);
      if (state['after'] == null) {
        return UndoPlan(action: action, serverBranches: servers);
      }
      final before = _Snapshot.fromJson(
        state['before'] as Map<String, dynamic>,
      );
      final after = _Snapshot.fromJson(state['after'] as Map<String, dynamic>);
      final old = before.tree?.sha;
      final made = after.tree?.sha;
      final sent = await _sent(repo, _time(id)!, before, after);
      String? message;
      CommitSha? revertable;
      if (made != null && made != old) {
        final [parents, body] = (await _runner.run(repo.path, [
          'log',
          '-1',
          '--format=%P%x00%B',
          made,
        ])).split('\x00');
        if (RegExp('^(Redo )?(Commit|Amend) ').hasMatch(action)) {
          message = body.trim();
        } else if (old != null &&
            RegExp('^Undo (Commit|Amend) ').hasMatch(action)) {
          message = (await _runner.run(repo.path, [
            'log',
            '-1',
            '--format=%B',
            old,
          ])).trim();
        }
        if (parents.trim() == old) revertable = CommitSha(made);
      }
      return UndoPlan(
        action: action,
        serverBranches: servers,
        message: message,
        sentTo: sent?.to,
        replaced: sent?.replaced,
        revertable: sent == null ? null : revertable,
      );
    },
  );

  /// The branch of a server a push has brought the outcome of the action to,
  /// and the commit it replaced there when the action was that push.
  Future<({String to, CommitSha? replaced})?> _sent(
    RepoLocation repo,
    DateTime time,
    _Snapshot before,
    _Snapshot after,
  ) async {
    const remotes = 'refs/remotes/';
    for (final MapEntry(key: ref, value: sha) in after.refs.entries) {
      if (sha == null || before.refs[ref] == sha) continue;
      if (ref.startsWith(remotes)) {
        return (
          to: ref.substring(remotes.length),
          replaced: switch (before.refs[ref]) {
            final old? => CommitSha(old),
            null => null,
          },
        );
      }
      if (!ref.startsWith(_heads)) continue;
      final name = ref.substring(_heads.length);
      final holders = await _runner.run(repo.path, [
        'for-each-ref',
        '--contains=$sha',
        '--format=%(refname)',
        remotes,
      ]);
      for (final holder in const LineSplitter().convert(holders)) {
        if (!holder.endsWith('/$name')) continue;
        final log = await _runner.capture(repo.path, [
          'log',
          '-g',
          '-n20',
          '--date=unix',
          '--format=%gd %gs',
          holder,
        ]);
        for (final line in const LineSplitter().convert(log.stdout as String)) {
          // `origin/main@{<time>} update by push`
          final at = RegExp(r'@\{(\d+)\} update by push$').firstMatch(line)?[1];
          if (at == null) continue;
          final pushed = DateTime.fromMillisecondsSinceEpoch(
            int.parse(at) * 1000,
          );
          // Git keeps whole seconds.
          if (!pushed.isBefore(time.subtract(const Duration(seconds: 1)))) {
            return (to: holder.substring(remotes.length), replaced: null);
          }
        }
      }
    }
    return null;
  }

  @override
  Future<GitResult<String>> restore(RepoLocation repo, String id) async {
    final record = ActionRecord.current;
    final result = await _guard(() => _restoreIn(repo, id, record));
    if (result case GitSuccess(:final value)) record?.point = value;
    return result;
  }

  Future<String> _restoreIn(
    RepoLocation repo,
    String id,
    ActionRecord? record,
  ) async {
    final store = await _store(repo);
    final summary = (await store.summaries())[id];
    if (summary == null) {
      throw const _Refused('This restore point no longer exists.');
    }
    record?.action = _undoing(summary['action'] as String);
    // Nothing ends a stash in conflict but solving its files, so it can be
    // taken back with part of them solved.
    final own = (await _reader.gitDirs(repo.path)).own;
    final noted = WaitingPoint.read(own, WaitingPoint.stashFile);
    var waits = noted?.point == id;
    if (waits && !await _isStillStash(repo, store, own, noted!)) {
      WaitingPoint.delete(own, WaitingPoint.stashFile);
      waits = false;
    }
    if (waits && (await _git.listUnmergedPaths(repo)).isNotEmpty) {
      await _complete(repo, store, id);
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
    final made = await _madeStashes(
      repo,
      id,
      summary['action'] as String,
      before,
      after,
      (state['stored'] as List?)?.cast(),
    );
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
      final undo = await _restore(
        repo,
        store,
        summary['action'] as String,
        target,
        after,
        made,
        dirs.own,
        lock,
        record,
      );
      if (waits) WaitingPoint.delete(own, WaitingPoint.stashFile);
      return undo;
    } finally {
      lock?.release();
    }
  }

  /// The stashes of [after] the action made itself. Another folder of the
  /// repository can make one while it runs, and that one stays.
  Future<List<StashEntry>> _madeStashes(
    RepoLocation repo,
    String id,
    String action,
    _Snapshot before,
    _Snapshot after,
    List<String>? stored,
  ) async {
    final added = _missing(after.stashes ?? const [], before.stashes ?? []);
    if (stored != null) {
      return [
        for (final entry in added)
          if (stored.contains(entry.sha)) entry,
      ];
    }
    // Undos of older versions did not note what they brought back.
    if (action.startsWith('Undo ') || action.startsWith('Redo ')) return added;
    final tree = before.tree;
    if (tree == null) {
      // A stash is dropped, or one from before the action is brought back.
      if (_missing(before.stashes ?? [], after.stashes ?? []).isNotEmpty) {
        return const [];
      }
      final start = _time(id)!.millisecondsSinceEpoch ~/ 1000;
      return [
        for (final entry in added)
          if (await _madeAt(repo, entry) case final at? when at <= start) entry,
      ];
    }
    final branch = tree.branch?.substring(_heads.length) ?? '(no branch)';
    final made = <StashEntry>[];
    for (final entry in added) {
      final result = await _runner.capture(repo.path, [
        'log',
        '-1',
        '--no-show-signature',
        '--format=%H%x00%P%x00%s',
        '${entry.sha}^1',
        '--',
      ]);
      if (result.exitCode != 0) continue;
      final [base, parents, subject, ...] = (result.stdout as String).split(
        '\x00',
      );
      final own = entry.message == 'autostash'
          // Git put away what was not staged after the app made this commit.
          ? parents == tree.sha && subject.startsWith('fixup! ')
          : base == tree.sha &&
                after.tree?.sha == tree.sha &&
                (_stashedOn.firstMatch(entry.message)?[1] ?? branch) == branch;
      if (own) made.add(entry);
    }
    return made;
  }

  /// When git made [entry], in seconds.
  Future<int?> _madeAt(RepoLocation repo, StashEntry entry) async {
    final result = await _runner.capture(repo.path, [
      'log',
      '-1',
      '--no-show-signature',
      '--format=%ct',
      entry.sha,
      '--',
    ]);
    return int.tryParse((result.stdout as String).trim());
  }

  /// The branch git names in the message of a stash.
  static final _stashedOn = RegExp('^(?:WIP on|On) ([^:]+): ');

  static String _undoing(String action) => action.startsWith('Undo ')
      ? 'Redo ${action.substring(5)}'
      : action.startsWith('Redo ')
      ? 'Undo ${action.substring(5)}'
      : 'Undo $action';

  Future<String> _restore(
    RepoLocation repo,
    RestorePointStore store,
    String action,
    _Snapshot before,
    _Snapshot after,
    List<StashEntry> made,
    String gitDir,
    IndexLock? lock,
    ActionRecord? record,
  ) async {
    final restorer = WorktreeRestorer(_runner, store);
    final scope = _scopeOf(before);
    final now = await _read(repo, scope);
    final changed = [
      ..._differences(after, now, _reconfigured(before, after)),
      if (before.stashes case final stashes?) ...[
        for (final entry in made)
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
    final inUse = await _inUse(repo, before, after);
    if (inUse.isNotEmpty) {
      throw _Refused(
        'Nothing was restored, because it would take away or move a branch '
        'that is in use: ${inUse.join(', ')}. Leave the branch there, then '
        'try again.',
      );
    }

    final stored = _missing(before.stashes ?? [], after.stashes ?? const []);
    final undoes = _undoing(action);
    final redo = await _save(repo, store, undoes, (
      refs: scope.refs,
      settings: scope.settings,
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
      await (record == null ? body() : record.within(body));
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
      if (before.stashes != null) {
        await step('stashes', () async {
          for (final entry in stored.reversed) {
            await _stashes.store(repo.path, entry);
          }
          for (final entry in made) {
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
    await _complete(repo, store, redo, stored: stored);
    return redo;
  }

  /// Names of what differs between [after] and [now].
  /// The settings count for the branches in [settingsOf].
  List<String> _differences(
    _Snapshot after,
    _Snapshot now,
    Iterable<String> settingsOf,
  ) {
    final a = after.tree;
    final b = now.tree;
    return [
      for (final MapEntry(key: ref, value: sha) in after.refs.entries)
        // The branch behind an alias can move: only the alias is written.
        if (after.symbolic[ref] != now.symbolic[ref] ||
            after.symbolic[ref] == null && now.refs[ref] != sha)
          ref.replaceFirst(RegExp('^refs/[^/]+/'), ''),
      for (final name in settingsOf)
        if (!_same(after.branchConfig[name], now.branchConfig[name]))
          'the settings of $name',
      if (a != null && b != null) ...[
        if (a.branch != b.branch || a.sha != b.sha) 'HEAD',
        if (b.rebasing || !_equal(a.gitOperation, b.gitOperation))
          'the merge or rebase in progress',
        for (final path in a.index.keys)
          if (a.index[path] != b.index[path]) 'staged $path',
        for (final path in a.files.keys)
          if (!SavedFile.isStill(a.files[path], b.files[path])) path,
      ],
      for (final MapEntry(key: path, value: tree) in after.worktrees.entries)
        if (!_isStill(tree, now.worktrees[path])) 'worktree $path',
    ];
  }

  bool _isStill(WorktreeSnapshot? saved, WorktreeSnapshot? now) {
    if (saved == null || now == null) return saved == now;
    String rest(WorktreeSnapshot tree) => jsonEncode(
      {...tree.toJson(), 'operation': tree.gitOperation}..remove('files'),
    );
    return rest(saved) == rest(now) &&
        saved.files.length == now.files.length &&
        saved.files.entries.every(
          (file) => SavedFile.isStill(file.value, now.files[file.key]),
        );
  }

  /// The branches that were there before and after the action, and those of
  /// which only the settings count, with other settings.
  List<String> _reconfigured(_Snapshot before, _Snapshot after) => [
    for (final MapEntry(key: ref, value: sha) in before.refs.entries)
      if (ref.startsWith(_heads) && sha != null && after.refs[ref] != null)
        if (ref.substring(_heads.length) case final name
            when !_same(before.branchConfig[name], after.branchConfig[name]))
          name,
    for (final ref in before.settingsOnly)
      if (ref.substring(_heads.length) case final name
          when !_same(before.branchConfig[name], after.branchConfig[name]))
        name,
  ];

  bool _same(List<(String, String)>? a, List<(String, String)>? b) =>
      const ListEquality<(String, String)>().equals(
        a ?? const [],
        b ?? const [],
      );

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

  /// The branches a restore deletes or moves although a worktree needs them,
  /// each with the place, unless it moves the HEAD of that worktree as well.
  Future<List<String>> _inUse(
    RepoLocation repo,
    _Snapshot before,
    _Snapshot after,
  ) async {
    final moved = [
      for (final MapEntry(key: ref, value: sha) in after.refs.entries)
        if (ref.startsWith(_heads) &&
            sha != null &&
            (before.refs[ref] != sha ||
                before.symbolic[ref] != after.symbolic[ref]))
          ref.substring(_heads.length),
    ];
    if (moved.isEmpty) return const [];
    bool goesAlong(String path) =>
        before.tree != null && _samePath(before.tree!.path, path) ||
        before.worktrees.entries.any(
          // One that was detached before is not detached again.
          (tree) =>
              _samePath(tree.key, path) &&
              (tree.value == null || tree.value!.branch != null),
        );
    final same = await _reader.sameBranch(repo.path);
    final trees = await _worktrees(repo);
    final current = before.tree == null ? null : after.tree!.branch;
    String place(int i) =>
        i == 0 ? 'main worktree' : 'worktree ${trees[i].path}';
    return [
      for (final name in moved) ...[
        for (final (i, tree) in trees.indexed)
          if (same(tree.branch ?? '', name) && !goesAlong(tree.path))
            '"$name" is checked out in the ${place(i)}',
        // Git keeps the current branch out of any other use.
        if ('$_heads$name' != current)
          if (await _reader.branchUse(repo.path, name) case final use?)
            '"$name" is ${use[0].toLowerCase()}${use.substring(1)}',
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
    // Git does not make `a/b` in the transaction that removes `a`, nor `B` in
    // the one that removes `b` where the disk takes them for the same.
    final removed = [
      for (final MapEntry(key: ref, value: sha) in before.refs.entries)
        if (sha == null && after.refs[ref] != null) ref.toLowerCase(),
    ];
    final made = [
      for (final MapEntry(key: ref, value: sha) in before.refs.entries)
        if (sha != null && after.refs[ref] == null) ref.toLowerCase(),
    ];
    final apart = made.any(
      (ref) => removed.any(
        (old) =>
            old == ref || old.startsWith('$ref/') || ref.startsWith('$old/'),
      ),
    );
    for (final batch in [
      if (apart) ...[
        lines.where((line) => line.startsWith('delete ')),
        lines.where((line) => !line.startsWith('delete ')),
      ] else
        lines,
    ]) {
      if (batch.isEmpty) continue;
      await _runner.runWithStdin(
        repo.path,
        ['update-ref', '-m', 'gitopen: $message', '--stdin'],
        batch.map((line) => '$line\n').join(),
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
    final reconfigured = _reconfigured(before, after);
    for (final ref in [...before.refs.keys, ...before.settingsOnly]) {
      if (!ref.startsWith(_heads)) continue;
      final name = ref.substring(_heads.length);
      if (before.refs[ref] == null && after.refs[ref] != null) {
        await removeBranchConfig(_runner, repo, name);
      } else if (reconfigured.contains(name) ||
          before.refs[ref] != null && after.refs[ref] == null) {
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
    final store = await _store(repo);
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
              // A branch cannot be at an annotated tag.
              'create $_heads$name $sha^{commit}\n',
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

  bool _samePath(String a, String b) =>
      p.equals(p.normalize(a), p.normalize(b));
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
