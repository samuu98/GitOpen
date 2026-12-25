import 'dart:async';
import 'dart:convert';

import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/lost_work.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/stash_list.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';

/// Where a commit was last seen, and what took it away.
typedef _Trace = ({
  LostKind kind,
  String reason,
  DateTime at,
  String? branch,
  String? message,
});

typedef _Commit = ({
  String sha,
  List<String> parents,
  DateTime date,
  String author,
  String email,
  String message,
});

/// How many commits have their files read: more than that is a history to
/// browse, not to list.
const _mostWithFiles = 2000;

const _heads = 'refs/heads/';

final class GitCliLostWork implements LostWorkOperations {
  GitCliLostWork({required GitProcessRunner runner}) : _runner = runner;
  final GitProcessRunner _runner;

  @override
  Stream<LostWorkFound> find(RepoLocation repo) {
    final stop = Completer<void>();
    late final StreamController<LostWorkFound> out;
    out = StreamController(
      onListen: () => unawaited(
        _Search(_runner, repo.path, out, stop.future).run().then(
          (_) => out.close(),
          onError: (Object error, StackTrace stack) {
            if (!stop.isCompleted) out.addError(error, stack);
            return out.close();
          },
        ),
      ),
      onCancel: stop.complete,
    );
    return out.stream;
  }

  @override
  Future<Set<String>> branchNames(RepoLocation repo) async =>
      (await _branches(_runner, repo.path)).toSet();

  @override
  Future<GitResult<void>> storeStash(RepoLocation repo, LostWork work) =>
      GitResultRunner(_runner).guard(
        () async {
          final entry = (sha: work.sha!.value, message: work.title);
          await StashList(_runner).store(repo.path, entry);
          return const GitSuccess(null);
        },
      );

  @override
  Future<GitResult<void>> restoreSettings(
    RepoLocation repo,
    LostWork work,
    String name,
  ) => GitResultRunner(_runner).guard(() async {
    final names = await _runner.capture(repo.path, [
      'config',
      '--local',
      '-z',
      '--name-only',
      '--get-regexp',
      r'^branch\.',
    ]);
    final set = (names.stdout as String).split('\x00');
    if (set.any(
      (key) => [name, work.branch].contains(
        RegExp(r'^branch\.(.+)\.[^.]+$', dotAll: true).firstMatch(key)?[1],
      ),
    )) {
      return const GitSuccess(null);
    }
    for (final (key, value) in await _settingsOf(repo, work)) {
      await _runner.run(repo.path, [
        'config',
        '--local',
        '--add',
        'branch.$name.$key',
        value,
      ]);
    }
    return const GitSuccess(null);
  });

  /// The settings the newest restore point has of the branch of [work], from
  /// when it was at the same commit.
  Future<List<(String, String)>> _settingsOf(
    RepoLocation repo,
    LostWork work,
  ) async {
    final store = await _store(_runner, repo.path);
    final ids = (await store.summaries()).keys.toList()
      ..sort((a, b) => b.compareTo(a));
    final states = await store.readAll(ids);
    for (final state in ids.map((id) => states[id]).nonNulls) {
      for (final side in [state['after'], state['before']]) {
        if (side is! Map<String, dynamic>) continue;
        final refs = side['refs'] as Map<String, dynamic>;
        if (refs['$_heads${work.branch}'] != work.sha!.value) continue;
        final settings = side['branchConfig'] as Map<String, dynamic>;
        return [
          for (final [key, value]
              in (settings[work.branch] as List? ?? const [])
                  .cast<List<dynamic>>())
            (key as String, value as String),
        ];
      }
    }
    return const [];
  }
}

Future<RestorePointStore> _store(
  GitProcessRunner runner,
  String dir, {
  Future<void>? cancel,
}) async {
  final common = await runner.run(dir, [
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ], cancel: cancel);
  return RestorePointStore(runner, dir, common.trim());
}

Future<List<String>> _branches(GitProcessRunner runner, String dir) async =>
    const LineSplitter().convert(
      await runner.run(dir, [
        'for-each-ref',
        '--format=%(refname:lstrip=2)',
        _heads,
      ]),
    );

final class _Search {
  _Search(this._runner, this._dir, this._out, this._stop);
  final GitProcessRunner _runner;
  final String _dir;
  final StreamController<LostWorkFound> _out;
  final Future<void> _stop;

  final Map<String, _Trace> _traces = {};
  final Map<String, _Commit> _lost = {};
  final Map<String, List<String>> _files = {};
  List<LostWork> _saved = const [];

  /// Where an update of a stack moved a branch from, and to.
  final Map<String, String> _moved = {};

  /// The commits such an update made again.
  final Set<String> _remade = {};
  late Set<String> _live;

  Future<void> run() async {
    final (log, points, names, stashes) = await (
      _runner
          .run(_dir, [
            'log',
            '-g',
            '--all',
            '--date=unix',
            '--format=%H%x00%gD%x00%gs',
          ], cancel: _stop)
          .onError<GitProcessException>((_, _) => ''),
      _points(),
      _branches(_runner, _dir),
      StashList(_runner).read(_dir),
    ).wait;
    _live = names.toSet();
    _readReflogs(log);
    points.forEach(_trace);
    final live = {for (final stash in stashes) stash.sha};
    await _walk(_traces.keys, live);
    await _leaveOutRemade();
    _tell(searching: true);
    await _readFiles();
    _tell(searching: true);

    final checked = await _runner.capture(_dir, [
      'fsck',
      '--no-reflogs',
      '--connectivity-only',
      '--no-progress',
    ], cancel: _stop);
    if (_out.isClosed || !_out.hasListener) return;
    final dangling = [
      for (final line in const LineSplitter().convert(
        checked.stdout as String,
      ))
        if (line.startsWith('dangling commit ')) line.substring(16),
    ]..removeWhere(_lost.containsKey);
    await _walk(dangling, live);
    await _readFiles();
    _tell(searching: false);
  }

  /// Keeps the trace that says the most of [sha], or else the last one. A
  /// restore point is taken just before the reflog tells the same.
  void _trace(String sha, _Trace trace) {
    final known = _traces[sha];
    if (known != null) {
      if (trace.reason == _unknown) return;
      if (known.kind != trace.kind) {
        if (trace.kind == LostKind.commit) return;
      } else if (known.reason != _unknown &&
          known.at.difference(trace.at) > const Duration(minutes: 1)) {
        return;
      }
    }
    _traces[sha] = trace;
  }

  void _readReflogs(String log) {
    // Git mixes the refs, by time.
    final newer = <String, (String, DateTime)>{};
    for (final line in const LineSplitter().convert(log)) {
      final [sha, selector, ...rest] = line.split('\x00');
      final at = selector.lastIndexOf('@{');
      if (at < 0) continue;
      final name = selector.substring(0, at);
      final time = DateTime.fromMillisecondsSinceEpoch(
        (int.tryParse(selector.substring(at + 2, selector.length - 1)) ?? 0) *
            1000,
      );
      // The entries of the stash are the stashes there are.
      if (name == 'refs/stash') continue;
      final branch = name.startsWith(_heads)
          ? name.substring(_heads.length)
          : null;
      final (message, left) = newer[name] ?? ('', time);
      final (reason, deleted) = _whyReflog(message);
      _trace(sha, (
        kind: deleted == null ? LostKind.commit : LostKind.branch,
        reason: reason,
        at: left,
        branch: deleted ?? branch,
        message: null,
      ));
      newer[name] = (rest.join('\x00'), time);
    }
  }

  static final _checkout = RegExp(r'^checkout: moving from (\S+) to ');
  static final _hash = RegExp(r'^[0-9a-f]{40}([0-9a-f]{24})?$');

  /// Why the reflog entry [message] left the commit before it behind, and the
  /// branch it was on when that one is gone.
  (String, String?) _whyReflog(String message) {
    if (_checkout.firstMatch(message)?[1] case final from?) {
      if (_hash.hasMatch(from)) return ('Made on no branch', null);
      if (!_live.contains(from)) return ('Branch deleted', from);
      return (_unknown, null);
    }
    if (message.startsWith('reset:')) return ('Left behind by a reset', null);
    if (message.startsWith('rebase')) return ('Left behind by a rebase', null);
    if (message.startsWith('commit (amend)')) {
      return ('Replaced by an amend', null);
    }
    return (_unknown, null);
  }

  /// The commits and stashes the restore points know, and in [_saved] the
  /// files.
  Future<Map<String, _Trace>> _points() async {
    final store = await _store(_runner, _dir, cancel: _stop);
    final summaries = await store.summaries();
    final states = await store.readAll(summaries.keys.toList());
    final traces = <String, _Trace>{};
    final files = <LostWork>[];
    final undone = <String, int>{};
    final newestFirst = states.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final id in newestFirst) {
      final at = DateTime.tryParse(id.split('-').first);
      if (at == null) continue;
      final action = summaries[id]!['action'] as String;
      final before = states[id]!['before'] as Map<String, dynamic>;
      final after = states[id]!['after'] as Map<String, dynamic>?;
      final refs = after?['refs'] as Map<String, dynamic>? ?? const {};
      for (final MapEntry(key: ref, value: sha)
          in (before['refs'] as Map<String, dynamic>).entries) {
        if (sha is! String || refs[ref] == sha) continue;
        final branch = ref.startsWith(_heads)
            ? ref.substring(_heads.length)
            : null;
        if (branch != null &&
            refs[ref] is String &&
            _base(before, branch) != _base(after, branch)) {
          _moved.putIfAbsent(sha, () => refs[ref] as String);
        }
        final gone = after != null && refs[ref] == null;
        traces.putIfAbsent(
          sha,
          () => (
            kind: gone && branch != null ? LostKind.branch : LostKind.commit,
            reason: gone && branch != null
                ? 'Branch deleted'
                : gone && ref.startsWith('refs/tags/')
                ? 'Tag deleted'
                : _whyAction(action),
            at: at,
            branch: branch,
            message: null,
          ),
        );
      }
      final kept = {
        for (final [sha, _]
            in (after?['stashes'] as List? ?? const []).cast<List<dynamic>>())
          sha,
      };
      for (final [sha, message]
          in (before['stashes'] as List? ?? const []).cast<List<dynamic>>()) {
        if (after == null || kept.contains(sha)) continue;
        traces.putIfAbsent(
          sha as String,
          () => (
            kind: LostKind.stash,
            reason: action.startsWith('Pop ')
                ? 'Stash popped'
                : 'Stash dropped',
            at: at,
            branch: null,
            message: message as String,
          ),
        );
      }
      if (undone[action] case final times? when times > 0) {
        undone[action] = times - 1;
        continue;
      }
      if (action.startsWith('Undo ')) {
        undone.update(
          action.substring(5),
          (times) => times + 1,
          ifAbsent: () => 1,
        );
        continue;
      }
      final paths = [
        ..._changed(before['tree'], after?['tree']),
        for (final MapEntry(:key, :value)
            in (before['worktrees'] as Map<String, dynamic>).entries)
          ..._changed(
            value,
            (after?['worktrees'] as Map<String, dynamic>?)?[key],
          ),
      ];
      if (paths.isEmpty) continue;
      files.add(
        LostWork(
          kind: LostKind.files,
          title: action,
          reason: after == null
              ? 'The action did not finish'
              : 'Changed or deleted by this action',
          lostAt: at,
          files: paths,
          point: id,
        ),
      );
    }
    _saved = files;
    return traces;
  }

  /// The commit the own ones of [branch] start from, as [state] has it. Only
  /// an update of its stack changes it together with the branch.
  static Object? _base(Map<String, dynamic>? state, String branch) => [
    for (final [key, value]
        in ((state?['branchConfig'] as Map<String, dynamic>?)?[branch]
                    as List? ??
                const [])
            .cast<List<dynamic>>())
      if (key == 'gitopen-base') value,
  ].firstOrNull;

  /// Takes the commits an update of a stack, its abort, its undo or its redo
  /// made again out of [_lost]: what the person wrote is in the other ones. One
  /// it left out stays, and so does one a conflict was solved in.
  Future<void> _leaveOutRemade() async {
    for (final MapEntry(key: from, value: to) in _moved.entries) {
      if (!_lost.containsKey(from)) continue;
      // Git keeps the author, the date and the message of what it makes again.
      final result = await _runner.capture(_dir, [
        'log',
        '--no-show-signature',
        '--left-right',
        '--format=%m%x00%H%x00%ae%x00%at%x00%B%x01',
        '$from...$to',
        '--',
      ], cancel: _stop);
      if (result.exitCode != 0) continue;
      final old = <String, String>{};
      final now = <String, List<String>>{};
      for (final entry in (result.stdout as String).split('\x01')) {
        final [side, ...fields] = entry.trimLeft().split('\x00');
        if (fields.length != 4) continue;
        final written = fields.skip(1).join('\x00').trim();
        if (side != '<') {
          now.putIfAbsent(written, () => []).add(fields.first);
        } else if (_lost.containsKey(fields.first)) {
          old[fields.first] = written;
        }
      }
      final patches = await _patches({
        for (final MapEntry(key: sha, value: written) in old.entries)
          if (now[written] case final made?) ...[sha, ...made],
      });
      // The parent can have taken them as one commit: then none is made again.
      final (changed, differing) = await (
        _paths(['$to...$from']),
        _paths([from, to]),
      ).wait;
      final allThere = !changed.any(differing.contains);
      _remade.addAll([
        for (final MapEntry(key: sha, value: written) in old.entries)
          if (switch (now[written]) {
            null => allThere,
            final made => made.any((other) => patches[other] == patches[sha]),
          })
            sha,
      ]);
    }
    _lost.removeWhere((sha, _) => _remade.contains(sha));
  }

  /// What each of [commits] changes, without where: as `git patch-id` tells
  /// them apart, but also by white space and by the content of binary files.
  /// For a merge, or without any change, it is the whole tree.
  Future<Map<String, String>> _patches(Set<String> commits) async {
    if (commits.isEmpty) return const {};
    final out = await _runner.runWithInputBytes(_dir, [
      ...gitDiffConfig,
      'log',
      '--no-walk=unsorted',
      '--stdin',
      '--no-show-signature',
      '--format=%x01%H %T %P',
      '--patch',
      '--full-index',
      '--no-renames',
      '--submodule=short',
      ...gitDiffOptions,
    ], utf8.encode([for (final sha in commits) '$sha\n'].join()));
    final patches = <String, String>{};
    // No line of a patch starts with this character, and every byte counts.
    for (final entry in '\n${latin1.decode(out)}'.split('\n\x01').skip(1)) {
      final [header, ...lines] = entry.split('\n');
      final [sha, tree, ...parents] = header.trim().split(' ');
      final patch = [
        for (final (i, line) in lines.indexed)
          if (line.startsWith('@@ '))
            '@@'
          else if (line.isNotEmpty &&
              (!line.startsWith('index ') ||
                  (lines.elementAtOrNull(i + 1) ?? '').startsWith('Binary ')))
            line,
      ];
      patches[sha] = parents.length > 1 || patch.isEmpty
          ? tree
          : patch.join('\n');
    }
    return patches;
  }

  Future<Set<String>> _paths(List<String> between) async => {
    ...(await _runner.run(_dir, [
      'diff',
      '--name-only',
      '--no-renames',
      '--no-ext-diff',
      '-z',
      ...between,
      '--',
    ], cancel: _stop)).split('\x00').where((path) => path.isNotEmpty),
  };

  /// The paths of the worktree [before] whose own content is not there
  /// [after].
  static List<String> _changed(Object? before, Object? after) {
    if (before is! Map<String, dynamic>) return const [];
    final now = after is Map<String, dynamic>
        ? after['files'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return [
      for (final MapEntry(key: path, value: state)
          in (before['files'] as Map<String, dynamic>).entries)
        if (state is String &&
            (state.startsWith('${SavedFile.file} ') ||
                state.startsWith('${SavedFile.executable} ') ||
                state.startsWith('${SavedFile.link} ')) &&
            now[path] != state)
          path,
    ];
  }

  static String _whyAction(String action) {
    if (action.startsWith('Undo ')) return 'Left behind by an undo';
    if (action.startsWith('Reset ')) return 'Left behind by a reset';
    if (action.startsWith('Amend ')) return 'Replaced by an amend';
    if (action.startsWith('Rebase ') || action.contains('rebase')) {
      return 'Left behind by a rebase';
    }
    if (action.startsWith('Force push ')) return 'Replaced by a force push';
    return 'Left behind by: $action';
  }

  /// Adds to [_lost] the commits [from] leads to that nothing else reaches.
  /// The ones the app keeps for itself lead to what they keep.
  Future<void> _walk(Iterable<String> from, Set<String> stashes) async {
    if (from.isEmpty) return;
    final args = [
      'log',
      '--no-show-signature',
      '--ignore-missing',
      '--format=%H%x00%P%x00%ct%x00%an%x00%ae%x00%ce%x00%B%x01',
      '--stdin',
      '--not',
      '--exclude=$keepRefPrefix*',
      '--exclude=$keepTagPrefix*',
      '--all',
      ...stashes,
    ];
    final result = await _runner.capture(
      _dir,
      args,
      input: utf8.encode([for (final sha in from) '$sha\n'].join()),
      cancel: _stop,
    );
    if (result.exitCode != 0) {
      throw GitProcessException(args, result.exitCode, '${result.stderr}');
    }
    final own = <String>{};
    for (final entry in (result.stdout as String).split('\x01')) {
      final fields = entry.trimLeft().split('\x00');
      if (fields.length != 7) continue;
      final commit = (
        sha: fields[0],
        parents: [
          for (final parent in fields[1].split(' '))
            if (parent.isNotEmpty) parent,
        ],
        date: DateTime.fromMillisecondsSinceEpoch(int.parse(fields[2]) * 1000),
        author: fields[3],
        email: fields[4],
        message: fields[6].trim(),
      );
      if (commit.email == restorePointEmail) {
        own.add(commit.sha);
      } else if (!_remade.contains(commit.sha) &&
          !(commit.email == previewEmail &&
              fields[5] == previewEmail &&
              fields[2] == '0')) {
        _lost[commit.sha] = commit;
      }
    }
  }

  Future<void> _readFiles() async {
    final wanted = _lost.keys
        .where((sha) => !_files.containsKey(sha))
        .take(_mostWithFiles)
        .toList();
    if (wanted.isEmpty) return;
    final result = await _runner.capture(
      _dir,
      [
        'log',
        '--no-walk=unsorted',
        '--stdin',
        '-m',
        '--first-parent',
        '--name-only',
        '-z',
        '--format=%x01%H',
      ],
      input: utf8.encode([for (final sha in wanted) '$sha\n'].join()),
      cancel: _stop,
    );
    for (final entry in (result.stdout as String).split('\x01').skip(1)) {
      final [sha, ...paths] = entry.split(RegExp(r'\x00\n?'));
      _files[sha.trim()] = [
        for (final path in paths)
          if (path.isNotEmpty) path,
      ];
    }
  }

  static final _stashSubject = RegExp('^(WIP on|On) .+: ');

  static bool _isStash(_Commit commit) =>
      (commit.parents.length == 2 || commit.parents.length == 3) &&
      _stashSubject.hasMatch(commit.message);

  void _tell({required bool searching}) {
    if (_out.isClosed) return;
    // What a stash was made on is work of its own.
    final led = {
      for (final commit in _lost.values)
        ...commit.parents.skip(_isStash(commit) ? 1 : 0),
    };
    final counted = <String>{};
    final work = <LostWork>[..._saved];
    for (final commit in _lost.values) {
      if (led.contains(commit.sha)) continue;
      final trace = _traces[commit.sha];
      final stash = _isStash(commit) || trace?.kind == LostKind.stash;
      final kind = stash ? LostKind.stash : trace?.kind ?? LostKind.commit;
      final subject = commit.message.split('\n').first;
      final title = trace?.message ?? subject;
      final series = stash ? [commit] : _series(commit, counted);
      final files = {
        for (final one in series) ...?_files[one.sha],
        // The untracked files of a stash.
        if (stash && commit.parents.length == 3) ...?_files[commit.parents[2]],
      };
      work.add(
        LostWork(
          kind: kind,
          title: switch (kind) {
            LostKind.branch => trace!.branch!,
            _ => title.isEmpty ? 'No message' : title,
          },
          reason: stash && trace?.kind != LostKind.stash
              ? 'Stash dropped'
              : trace?.reason ?? _unknown,
          lostAt: trace?.at ?? commit.date,
          sha: CommitSha(commit.sha),
          branch: trace?.branch,
          author: commit.author,
          message: commit.message,
          commits: series.length,
          files: _files.containsKey(commit.sha) ? files.toList() : null,
        ),
      );
    }
    work.sort((a, b) => b.lostAt.compareTo(a.lostAt));
    _out.add((work: work, searching: searching));
  }

  /// [tip] and the lost commits it leads to, without those [counted] with
  /// another one.
  List<_Commit> _series(_Commit tip, Set<String> counted) {
    final series = <_Commit>[];
    final next = [tip];
    while (next.isNotEmpty) {
      final commit = next.removeLast();
      if (!counted.add(commit.sha)) continue;
      series.add(commit);
      next.addAll([for (final parent in commit.parents) ?_lost[parent]]);
    }
    return series;
  }
}

const _unknown = 'No longer on a branch';
