import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_worktree_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_progress_parser.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:gitopen/infrastructure/git/stash_list.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:path/path.dart' as p;

const _heads = 'refs/heads/';

/// The effective git settings, by name as `git config --list` writes it.
typedef _Config = Map<String, List<String>>;

/// The remote-syncing commands (fetch/pull/push/clone) with progress parsing
/// and in-app credential injection.
final class GitCliSyncWriter {
  GitCliSyncWriter(this._runner);
  final GitProcessRunner _runner;
  static final _random = Random();

  GitResultRunner get _git => GitResultRunner(_runner);
  WorktreeSnapshotReader get _reader => WorktreeSnapshotReader(_runner);

  Stream<GitProgress> fetch(
    RepoLocation r, {
    String? remote,
    bool all = false,
    AuthSpec? auth,
  }) {
    final args = <String>['fetch', '--prune', '--progress'];
    if (all) {
      args.add('--all');
    } else if (remote != null) {
      args.addAll(['--', remote]);
    }
    return _runProgressStream(r.path, () => args, auth: auth);
  }

  Stream<GitProgress> fetchRefspec(
    RepoLocation r,
    String remote,
    String refspec, {
    AuthSpec? auth,
  }) => _runProgressStream(
    r.path,
    () => ['fetch', '--progress', '--', remote, refspec],
    auth: auth,
  );

  Future<GitResult<PullStart>> preparePull(
    RepoLocation r, {
    PullSource? from,
  }) => _git.guard(() async {
    final head = await _reader.head(r.path);
    final ref = head.branch;
    if (ref == null || !ref.startsWith(_heads)) {
      return const GitFailure(
        GitErrorKind.other,
        'You are not on a branch, so there is nothing to pull into.',
      );
    }
    final branch = ref.substring(_heads.length);
    if (from != null && from.branch != branch) {
      return GitFailure(
        GitErrorKind.other,
        'Switch to "${from.branch}" to pull into that branch.',
      );
    }
    final config = await _config(r.path);
    final sources = from == null
        ? config['branch.$branch.merge'] ?? const []
        : [from.ref];
    if (sources.length != 1) {
      return GitFailure(
        GitErrorKind.other,
        sources.isEmpty
            ? '"$branch" does not follow a branch on a server. Set its '
                  'upstream first.'
            : '"$branch" follows several branches. Pull it from a '
                  'terminal.',
      );
    }
    final remote =
        from?.remote ??
        config['branch.$branch.remote']?.last ??
        _defaultRemote(config);
    final source = sources.single;
    final tracking = remote == '.'
        ? source
        : _trackingRef(config, remote, source);
    String? forkPoint;
    String? previousTip;
    if (tracking != null && head.sha != null) {
      final tip = await _git.capture(r.path, [
        'rev-parse',
        '--verify',
        '--quiet',
        '$tracking^{commit}',
      ]);
      if (tip.exitCode == 0) previousTip = (tip.stdout as String).trim();
      // Fails when nothing is known, like `git pull --rebase` ignores.
      final result = await _git.capture(r.path, [
        'merge-base',
        '--fork-point',
        tracking,
        head.sha!,
      ]);
      if (result.exitCode == 0) {
        forkPoint = (result.stdout as String).trim();
      }
    }
    final recurse = config['submodule.recurse']?.last.toLowerCase();
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-'
        '${_random.nextInt(1 << 32).toRadixString(16)}';
    return GitSuccess(
      PullStart(
        branch: branch,
        head: head.sha,
        remote: remote,
        source: source,
        fetched: 'refs/gitopen/pull/$id',
        forkPoint: forkPoint,
        previousTip: previousTip,
        submoduleUrls:
            const {null, 'false', 'no', 'off', '0', ''}.contains(recurse)
            ? const []
            : {
                ..._urls([
                  await _submoduleSettings(r, r'^remote\..*\.url$'),
                ]),
                // Git fetches one another branch has too.
                for (final MapEntry(:key, :value) in config.entries)
                  if (key.startsWith('submodule.') &&
                      key.endsWith('.url') &&
                      remoteHost(value.last) != null)
                    value.last,
              }.toList(),
      ),
    );
  });

  /// Fetches what a pull fetches, and the pulled branch once more into the
  /// private ref: any other fetch can replace `FETCH_HEAD`.
  Stream<GitProgress> fetchForPull(
    RepoLocation r,
    PullStart start, {
    AuthSpec? auth,
  }) => _runProgressStream(
    r.path,
    () async => [
      'fetch',
      '--progress',
      '--',
      start.remote,
      ...?(await _config(r.path))['remote.${start.remote}.fetch'],
      '+${start.source}:${start.fetched}',
    ],
    auth: auth,
  );

  /// Null when [start] is still where the worktree is.
  Future<GitFailure<T>?> _moved<T>(RepoLocation r, PullStart start) async {
    final now = await _reader.head(r.path);
    if (now.branch == '$_heads${start.branch}' && now.sha == start.head) {
      return null;
    }
    return GitFailure(
      GitErrorKind.other,
      '"${start.branch}" was switched or changed during the fetch. Pull '
      'again to integrate.',
    );
  }

  Future<GitResult<String?>> fetchedByPull(
    RepoLocation r,
    PullStart start,
    PullStrategy strategy,
  ) => _git.guard(() async {
    if (await _moved<String?>(r, start) case final failure?) return failure;
    final sha = (await _runner.run(r.path, [
      'rev-parse',
      '--verify',
      '${start.fetched}^{commit}',
    ])).trim();
    final head = start.head;
    final done =
        head != null &&
        await isAncestor(_git, r, sha, head) &&
        !(strategy == PullStrategy.rebase && await _rewritten(r, start, sha));
    return GitSuccess(done ? null : sha);
  });

  Future<GitResult<int?>> rewrittenIncoming(RepoLocation r, PullStart start) =>
      _git.guard(() async {
        final head = start.head;
        final tips = {?start.previousTip, ?start.forkPoint};
        if (head == null ||
            start.remote == '.' ||
            tips.isEmpty ||
            !start.source.startsWith(_heads)) {
          return const GitSuccess(null);
        }
        if (await _moved<int?>(r, start) case final failure?) return failure;
        for (final tip in tips) {
          // What the branch holds of that tip: a merge brings back nothing
          // else.
          final held = await _git.capture(r.path, ['merge-base', head, tip]);
          if (held.exitCode != 0 ||
              await isAncestor(
                _git,
                r,
                (held.stdout as String).trim(),
                start.fetched,
              )) {
            continue;
          }
          final shallow = await _runner.run(r.path, [
            'rev-parse',
            '--is-shallow-repository',
          ]);
          if (shallow.trim() != 'false') break;
          final count = await _runner.run(r.path, [
            'rev-list',
            '--count',
            '$head..${start.fetched}',
            '--',
          ]);
          return GitSuccess(int.tryParse(count.trim()));
        }
        return const GitSuccess(null);
      });

  /// Whether the server dropped the commit the branch was started from.
  Future<bool> _rewritten(RepoLocation r, PullStart start, String sha) async =>
      start.forkPoint != null &&
      !await isAncestor(_git, r, start.forkPoint!, sha);

  Future<GitResult<PullStopped?>> integratePull(
    RepoLocation r,
    PullStart start,
    String sha,
    PullStrategy strategy, {
    AuthSpec? auth,
    bool stash = false,
  }) => _git.guard(() async {
    if (await _moved<PullStopped?>(r, start) case final failure?) {
      return failure;
    }
    // Neither command keeps ignored files, and no restore point has them.
    final ignored = await _ignoredInTheWay(r, start.head, sha, strategy);
    if (ignored.isNotEmpty) {
      return ignoredFilesFailure(ignored, 'Move them away and pull again.');
    }
    if (stash) {
      return _stashAndPull(
        r,
        start,
        () => integratePull(r, start, sha, strategy, auth: auth),
      );
    }
    final List<String> args;
    // A branch without commits has nothing to replay.
    if (strategy == PullStrategy.rebase && start.head != null) {
      final rewritten = await _rewritten(r, start, sha);
      if (await _recursesSubmodules(r) &&
          await _recordsSubmodules(
            r,
            (rewritten ? start.forkPoint : sha)!,
            start.head!,
          )) {
        return const GitFailure(
          GitErrorKind.other,
          'your own commits record new submodule commits, and with '
          'submodule.recurse git does not rebase those. Pull with a merge.',
        );
      }
      if (rewritten) {
        // Give git both tips in a private reflog. --onto with the old tip
        // alone compares patches against the wrong side of the rewrite.
        final upstream = '${start.fetched}-upstream';
        await _runner.run(r.path, [
          'update-ref',
          '--create-reflog',
          upstream,
          start.forkPoint!,
        ]);
        await _runner.run(r.path, [
          'update-ref',
          upstream,
          sha,
          start.forkPoint!,
        ]);
        args = ['rebase', '--fork-point', upstream];
      } else {
        args = ['rebase', sha];
      }
    } else {
      args = [
        'merge',
        '--no-overwrite-ignore',
        ?await _fastForward(r, start, strategy),
        if (start.head != null) ...['-m', await _mergeMessage(r, start, sha)],
        '--',
        sha,
      ];
    }
    final before = await openIntegration(r);
    final result = await _git.capture(r.path, args, auth: auth);
    if (result.exitCode == 0) return const GitSuccess(null);
    final open = await openIntegration(r);
    // Over a merge that was open before, git did nothing.
    if (open != null && open.id != before?.id) {
      final unmerged = await _git.listUnmergedPaths(r);
      final output = '${result.stdout}${result.stderr}';
      // A recorded resolution can leave no file in conflict. Without these
      // words something else stopped it, a hook for one, and git says what.
      if (unmerged.isNotEmpty ||
          [
            'CONFLICT',
            'Automatic merge failed',
            'could not apply',
            'Resolve all conflicts',
          ].any(output.contains)) {
        return GitSuccess(PullStopped(unmerged));
      }
    }
    final error = result.stderr as String;
    if (error.contains('cannot rebase:') &&
        (error.contains('unstaged changes') ||
            error.contains('uncommitted changes'))) {
      return GitFailure(GitErrorKind.dirtyWorkingTree, error);
    }
    throw GitProcessException(args, result.exitCode, error);
  });

  Future<GitResult<PullStopped?>> _stashAndPull(
    RepoLocation repo,
    PullStart start,
    Future<GitResult<PullStopped?>> Function() integrate,
  ) async {
    final dir = repo.path;
    final stashes = StashList(_runner);
    final name =
        'Before pulling ${start.branch} (${start.fetched.split('/').last})';
    final before = await stashes.tip(dir);
    await _runner.run(dir, ['stash', 'push', '-m', name]);
    final after = await stashes.tip(dir);
    if (after == null || after == before) {
      return const GitFailure(GitErrorKind.other, 'Nothing was stashed.');
    }
    final added = (await stashes.read(
      dir,
    )).where((entry) => entry.message.endsWith(name));
    if (added.length != 1) {
      return GitFailure(
        GitErrorKind.other,
        'Could not identify "$name" in Stashes. '
        'Check your changes before pulling again.',
      );
    }
    final saved = added.single.sha;
    final kept = 'Your work is still in Stashes under "$name".';
    final result = await integrate();
    switch (result) {
      case GitFailure(:final kind, :final message, :final rawOutput):
        // Nothing was pulled, so the work goes back where it was.
        if (await openIntegration(repo) == null &&
            await _bringBack(repo, saved)) {
          return GitFailure(kind, message, rawOutput);
        }
        return GitFailure(kind, '$message\n$kept');
      case GitSuccess(value: final stop?):
        return GitSuccess(
          PullStopped(
            stop.conflicts,
            stashNotice:
                'Pull stopped. Resolve the conflicts in Changes. $kept',
          ),
        );
      case GitSuccess():
        break;
    }
    final applied = await _git.capture(dir, [
      'stash',
      'apply',
      '--index',
      saved,
    ]);
    if (applied.exitCode != 0) {
      final conflicts = await _git.listUnmergedPaths(repo);
      final files = conflicts.isEmpty
          ? ''
          : '\nResolve conflicts in Changes for ${conflicts.join(', ')}.';
      return GitSuccess(
        PullStopped(
          conflicts,
          stashNotice:
              'Pulled, but could not bring back all your changes. $kept$files',
        ),
      );
    }
    try {
      await stashes.drop(dir, saved);
    } on GitProcessException catch (error) {
      return GitSuccess(
        PullStopped(
          const [],
          stashNotice:
              'Pulled and restored your work. '
              'Could not remove "$name" from Stashes. ${error.stderr}',
        ),
      );
    }
    return const GitSuccess(null);
  }

  Future<bool> _bringBack(RepoLocation repo, String saved) async {
    final applied = await _git.capture(repo.path, [
      'stash',
      'apply',
      '--index',
      saved,
    ]);
    if (applied.exitCode != 0) return false;
    try {
      await StashList(_runner).drop(repo.path, saved);
      return true;
    } on GitProcessException {
      return false;
    }
  }

  /// The option `git pull` gives its merge. A branch without commits can only
  /// move forward, whatever the settings say.
  Future<String?> _fastForward(
    RepoLocation r,
    PullStart start,
    PullStrategy strategy,
  ) async {
    if (strategy == PullStrategy.ffOnly || start.head == null) {
      return '--ff-only';
    }
    final setting = (await _config(r.path))['pull.ff']?.last;
    if (setting == null) return null;
    if (setting == 'only') return '--ff-only';
    const read = ['config', '--type=bool', '--get', 'pull.ff'];
    return (await _runner.run(r.path, read)).trim() == 'true'
        ? '--ff'
        : '--no-ff';
  }

  Future<bool> _recursesSubmodules(RepoLocation r) async {
    const read = ['config', '--type=bool', '--get', 'submodule.recurse'];
    final result = await _git.capture(r.path, read);
    return (result.stdout as String).trim() == 'true';
  }

  /// Whether git refuses to rebase the commits of [head] that [base] lacks: one
  /// of them, a merge included, adds or moves a submodule.
  Future<bool> _recordsSubmodules(
    RepoLocation r,
    String base,
    String head,
  ) async {
    // Git does not look when the branch has no submodules any more.
    if ((await _submodulePaths(r, head)).isEmpty) return false;
    final root = await _reader.root(r.path);
    final changes = await _runner.runWithStdin(root, [
      'diff-tree',
      '--stdin',
      '-r',
      '-c',
      '-z',
      '--ignore-submodules=none',
    ], await _runner.run(root, ['rev-list', '$base..$head', '--']));
    // The new mode is the last one before the hashes.
    final recorded = RegExp('^:+(?:[0-7]{6} )*160000 [0-9a-f]{40}');
    final fields = changes.split('\x00');
    var commit = head;
    for (var i = 0; i < fields.length; i++) {
      if (!fields[i].startsWith(':')) {
        commit = fields[i];
        continue;
      }
      final change = fields[i];
      final path = fields[++i];
      if (!recorded.hasMatch(change)) continue;
      // A link that `.gitmodules` does not name counts only with a repository.
      if (FileSystemEntity.typeSync(p.join(root, path, '.git')) !=
              FileSystemEntityType.notFound ||
          (await _submodulePaths(r, commit)).contains(path)) {
        return true;
      }
    }
    return false;
  }

  /// The submodules `.gitmodules` names in [commit].
  Future<Set<String>> _submodulePaths(RepoLocation r, String commit) async {
    final result = await _git.capture(r.path, [
      ...['config', '--blob', '$commit:.gitmodules', '-z'],
      ...['--get-regexp', r'^submodule\..*\.path$'],
    ]);
    return {
      for (final record in (result.stdout as String).split('\x00'))
        if (record.isNotEmpty) record.substring(record.indexOf('\n') + 1),
    };
  }

  Future<({String id, String? remote})?> openIntegration(RepoLocation r) async {
    final gitDir = (await _reader.gitDirs(r.path)).own;
    final rebase = rebaseFolder(gitDir);
    // Git writes either file once, when it starts.
    final started = File(
      rebase == null
          ? p.join(gitDir, 'MERGE_HEAD')
          : p.join(rebase.path, 'head-name'),
    );
    if (!started.existsSync()) return null;
    final branch = rebase == null ? '' : started.readAsStringSync().trim();
    // Dart rounds lastModified to whole seconds on Linux, but not stat.
    final since = started.statSync().modified.microsecondsSinceEpoch;
    return (
      id: '${started.path} $since',
      remote: branch.startsWith(_heads)
          ? (await _config(
              r.path,
            ))['branch.${branch.substring(_heads.length)}.remote']?.last
          : null,
    );
  }

  /// The settings that match [names] in every submodule that is here.
  Future<ProcessResult> _submoduleSettings(RepoLocation r, String names) =>
      _git.capture(r.path, [
        ...['submodule', 'foreach', '--quiet', '--recursive'],
        "git config -z --get-regexp '$names' || :",
      ]);

  /// The URLs that name a server in the output of `git config -z`.
  List<String> _urls(List<ProcessResult> settings) => {
    for (final result in settings)
      for (final record in (result.stdout as String).split('\x00'))
        record.substring(record.indexOf('\n') + 1),
  }.where((url) => remoteHost(url) != null).toList();

  Future<GitResult<SubmoduleUpdate?>> submodulesToUpdate(
    RepoLocation r,
    PullStart start,
  ) => _git.guard(() async {
    // Git leaves them alone when it pulls into a branch without commits.
    if (start.head == null || !await _recursesSubmodules(r)) {
      return const GitSuccess(null);
    }
    final status = await _git.capture(r.path, [
      ...['submodule', 'status', '--recursive'],
    ]);
    final waiting = [
      for (final line in const LineSplitter().convert(status.stdout as String))
        if (!line.startsWith(' ')) line,
    ];
    // Without a full answer git decides.
    if (status.exitCode == 0) {
      // Git lists the files of the submodules in use, and only the path of the
      // others.
      final files = waiting.isEmpty
          ? const <String>{}
          : (await _runner.run(r.path, [
              ...['ls-files', '-z', '--recurse-submodules'],
            ])).split('\x00').toSet();
      waiting.removeWhere(
        (line) =>
            line.startsWith('-') &&
            files.contains(line.substring(line.indexOf(' ') + 1)),
      );
      if (waiting.isEmpty) return const GitSuccess(null);
    }
    const urls = r'^(submodule|remote)\..*\.url$';
    // The settings of this repository and of the submodules it already has.
    return GitSuccess((
      urls: _urls([
        await _git.capture(r.path, ['config', '-z', '--get-regexp', urls]),
        await _submoduleSettings(r, urls),
        await _git.capture(r.path, [
          ...['config', '--file', '.gitmodules', '-z', '--get-regexp', urls],
        ]),
      ]),
      missing: await _withoutRepository(r.path, [
        for (final line in waiting)
          if (line.startsWith('-'))
            p.join(r.path, line.substring(line.indexOf(' ') + 1)),
      ]),
    ));
  });

  /// Those of the submodule folders [paths] in [root] git has to clone, by the
  /// worktree they are in. Git keeps the repository of one that lost its files.
  Future<Map<String, List<String>>> _withoutRepository(
    String root,
    List<String> paths,
  ) async {
    final found = <String, List<String>>{};
    for (final path in paths) {
      var folder = p.dirname(path);
      while (p.isWithin(root, folder) &&
          FileSystemEntity.typeSync(p.join(folder, '.git')) ==
              FileSystemEntityType.notFound) {
        folder = p.dirname(folder);
      }
      (found[folder] ??= []).add(
        p.split(p.relative(path, from: folder)).join('/'),
      );
    }
    for (final MapEntry(key: folder, value: inside) in found.entries) {
      final modules = p.join((await _reader.gitDirs(folder)).own, 'modules');
      final names = await _git.capture(folder, [
        ...['config', '--file', '.gitmodules', '-z'],
        ...['--get-regexp', r'^submodule\..*\.path$'],
      ]);
      for (final record in (names.stdout as String).split('\x00')) {
        final end = record.indexOf('\n');
        if (end < 0) continue;
        final name = record.substring(
          'submodule.'.length,
          end - '.path'.length,
        );
        if (File(p.join(modules, name, 'HEAD')).existsSync()) {
          inside.remove(record.substring(end + 1));
        }
      }
    }
    return found..removeWhere((_, inside) => inside.isEmpty);
  }

  Stream<GitProgress> cloneSubmodules(
    String folder,
    List<String> paths,
    PullStrategy strategy, {
    AuthSpec? auth,
  }) => _update(
    folder,
    paths,
    _updateSubmodules(strategy),
    auth: auth,
    explain: _submodulesNotUpdated,
  );

  /// Runs [update] for the submodules at [paths] in [folder]. Stopping it
  /// removes the clones that are not complete.
  Stream<GitProgress> _update(
    String folder,
    List<String> paths,
    List<String> update, {
    AuthSpec? auth,
    String Function(String error)? explain,
  }) {
    late final Directory modules;
    late final Set<String> known;
    return _runProgressStream(
      folder,
      () async {
        modules = Directory(
          p.join((await _reader.gitDirs(folder)).own, 'modules'),
        );
        known = _repositoriesIn(modules).toSet();
        return [
          ...update,
          '--',
          for (final path in paths) ':(literal)$path',
        ];
      },
      auth: auth,
      explain: explain,
      onStopped: () => _removeUnfinished(modules, known, [
        for (final path in paths) p.join(folder, path),
      ]),
    );
  }

  /// We deliberately do NOT force `protocol.file.allow=always`: that would
  /// re-enable the local/`file://` submodule transport git disables by default
  /// (CVE-2022-39253 mitigation). Submodules over https/ssh initialize fine;
  /// users who genuinely vendor local-path submodules can opt in via their own
  /// `git config protocol.file.allow` rather than have the client weaken it
  /// for everyone.
  Stream<GitProgress> updateSubmodule(
    RepoLocation r,
    String path, {
    required bool init,
    AuthSpec? auth,
  }) => _update(
    r.path,
    [path],
    ['submodule', 'update', '--progress', if (init) '--init'],
    auth: auth,
  );

  Future<GitResult<SubmoduleStart>> readSubmodule(
    RepoLocation r,
    String path,
  ) => _git.guard(() async {
    final folder = p.join(r.path, path);
    final modules = await _config(r.path, const ['--file', '.gitmodules']);
    final name = [
      for (final MapEntry(:key, :value) in modules.entries)
        if (key.startsWith('submodule.') &&
            key.endsWith('.path') &&
            value.last == path)
          key.substring(0, key.length - '.path'.length),
    ].firstOrNull;
    final config = await _config(r.path);
    // In a folder without a repository git would answer for this one.
    final cloned =
        FileSystemEntity.typeSync(p.join(folder, '.git')) !=
        FileSystemEntityType.notFound;
    final own = cloned ? await _config(folder) : const <String, List<String>>{};
    SubmoduleWork? work;
    // These two do not leave the commits the submodule is at.
    if (cloned &&
        !const {'merge', 'none'}.contains(config['$name.update']?.last)) {
      final head = (await _reader.head(folder)).sha;
      final recorded = await _runner.run(r.path, [
        ...['--literal-pathspecs', 'ls-files', '--stage', '--', path],
      ]);
      if (head != null && !recorded.contains(' $head ')) {
        final out = await _runner.run(folder, [
          ...['rev-list', '--count', head, '--not', '--branches', '--remotes'],
        ]);
        final count = int.parse(out.trim());
        if (count > 0) {
          work = (
            count: count,
            head: head,
            branch: 'kept-${head.substring(0, 8)}',
          );
        }
      }
    }
    return GitSuccess((
      urls: {
        ?modules['$name.url']?.last,
        ?config['$name.url']?.last,
        for (final MapEntry(:key, :value) in own.entries)
          if (key.startsWith('remote.') && key.endsWith('.url')) value.last,
      }.where((url) => remoteHost(url) != null).toList(),
      missing: (await _withoutRepository(r.path, [folder])).isNotEmpty,
      work: work,
    ));
  });

  Future<GitResult<void>> keepSubmoduleWork(
    RepoLocation r,
    String path,
    SubmoduleWork work,
  ) => _git.guard(() async {
    await _runner.run(p.join(r.path, path), [
      'branch',
      '--no-track',
      work.branch,
      work.head,
    ]);
    return const GitSuccess(null);
  });

  Stream<GitProgress> updatePulledSubmodules(
    RepoLocation r,
    PullStrategy strategy, {
    AuthSpec? auth,
  }) => _runProgressStream(
    r.path,
    () => _updateSubmodules(strategy),
    auth: auth,
    explain: _submodulesNotUpdated,
  );

  static List<String> _updateSubmodules(PullStrategy strategy) => [
    ...['submodule', 'update', '--progress', '--recursive'],
    if (strategy == PullStrategy.rebase) '--rebase' else '--checkout',
  ];

  static String _submodulesNotUpdated(String error) =>
      'Pulled, but the submodules were not updated: $error';

  /// The repositories of submodules in [folder], those inside them included.
  Iterable<String> _repositoriesIn(Directory folder) sync* {
    if (!folder.existsSync()) return;
    for (final child in folder.listSync(followLinks: false)) {
      if (child is! Directory) continue;
      if (File(p.join(child.path, 'HEAD')).existsSync()) {
        yield p.normalize(child.path);
        yield* _repositoriesIn(Directory(p.join(child.path, 'modules')));
      } else {
        yield* _repositoriesIn(child);
      }
    }
  }

  /// Removes the clones a stopped update left half done: git takes them for
  /// good ones, and every later update fails. [known] are the repositories in
  /// [modules] before it, [missing] the submodule folders without one.
  void _removeUnfinished(
    Directory modules,
    Set<String> known,
    List<String> missing,
  ) {
    // The index comes with the first checkout, the last step.
    final unfinished = {
      for (final path in _repositoriesIn(modules))
        if (!known.contains(path) && !File(p.join(path, 'index')).existsSync())
          path,
    };
    for (final path in missing) {
      final link = File(p.join(path, '.git'));
      if (!link.existsSync()) continue;
      final target = link.readAsStringSync().replaceFirst('gitdir:', '').trim();
      final repository = p.normalize(p.join(path, target));
      if (known.contains(repository) ||
          !unfinished.any(
            (other) =>
                p.equals(other, repository) || p.isWithin(repository, other),
          )) {
        continue;
      }
      unfinished.add(repository);
      for (final child in Directory(path).listSync(followLinks: false)) {
        child.deleteSync(recursive: true);
      }
    }
    for (final path in unfinished) {
      final repository = Directory(path);
      if (repository.existsSync()) repository.deleteSync(recursive: true);
    }
  }

  /// Ignored files in the place of files the pull of [sha] writes. A merge
  /// writes what the server added or changed since the common commit; a rebase
  /// starts from all of it, and then writes what each commit of the branch
  /// does. A change to a file the other side deleted is written too.
  Future<List<String>> _ignoredInTheWay(
    RepoLocation r,
    String? head,
    String sha,
    PullStrategy strategy,
  ) async {
    final root = await _reader.root(r.path);
    var from = head;
    if (head != null && strategy != PullStrategy.rebase) {
      final base = await _git.capture(root, ['merge-base', head, sha]);
      if (base.exitCode == 0) from = (base.stdout as String).trim();
    }
    final written = await _runner.run(root, [
      if (from == null)
        'ls-tree'
      else ...[
        'diff-tree',
        '--no-renames',
        '--diff-filter=d',
      ],
      '-r',
      '--name-only',
      '-z',
      ?from,
      sha,
    ]);
    final replayed = head == null || strategy != PullStrategy.rebase
        ? ''
        : await _runner.runWithStdin(root, [
            'diff-tree',
            '--stdin',
            '--root',
            '--no-commit-id',
            '--no-renames',
            '--diff-filter=d',
            '-r',
            '--name-only',
            '-z',
          ], await _runner.run(root, ['rev-list', '$sha..$head', '--']));
    return ignoredInTheWay(
      _runner,
      root,
      '$written$replayed'
          .split('\x00')
          .where((path) => path.isNotEmpty)
          .toSet(),
    );
  }

  /// The message `git pull` gives its merge.
  Future<String> _mergeMessage(
    RepoLocation r,
    PullStart start,
    String sha,
  ) async {
    final kind = start.source.startsWith(_heads) ? 'branch ' : '';
    final name = start.source.replaceFirst(_heads, '');
    var from = '';
    if (start.remote != '.') {
      final url = await _runner.run(r.path, [
        'ls-remote',
        '--get-url',
        '--',
        start.remote,
      ]);
      from = ' of ${redactSecrets(url.trim())}'.replaceFirst(
        RegExp(r'/*(\.git)?/*$'),
        '',
      );
    }
    return _runner.runWithStdin(r.path, [
      'fmt-merge-msg',
      '--no-log',
    ], "$sha\t\t$kind'$name'$from\n");
  }

  Future<void> finishPull(RepoLocation r, PullStart start) async {
    await _git.capture(r.path, ['update-ref', '-d', start.fetched]);
    if (start.forkPoint != null) {
      await _git.capture(r.path, [
        'update-ref',
        '-d',
        '${start.fetched}-upstream',
      ]);
    }
  }

  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool pushTags = false,
    AuthSpec? auth,
  }) {
    // `push.autoSetupRemote=true` makes a bare `git push` on a branch with
    // no upstream behave like `git push --set-upstream origin <branch>` —
    // it picks the default push remote, pushes to the same-name branch,
    // and records the upstream. Without it, the first push on a freshly
    // created branch fails with "no upstream branch" even when auth and
    // remote are configured correctly. The `-c` override must come before
    // the subcommand, like the credential helper's own overrides.
    final args = <String>[
      '-c',
      'push.autoSetupRemote=true',
      'push',
      '--progress',
    ];
    if (pushTags) args.add('--tags');
    if (remote != null) {
      args.addAll(['--', remote]);
      if (ref != null) args.add('$ref:$ref');
    }
    return _runProgressStream(
      r.path,
      () async => remote == null && !pushTags
          ? await _onlyCurrentBranch(r) ?? args
          : args,
      auth: auth,
    );
  }

  /// The push of the current branch alone, when git by itself would send other
  /// branches too, or in its place. Null when it would not.
  Future<List<String>?> _onlyCurrentBranch(RepoLocation r) async {
    final config = await _config(r.path);
    final branch = (await _reader.head(r.path)).branch;
    final name = branch?.replaceFirst(_heads, '');
    final remote = _pushRemote(config, name);
    final mirror = config['remote.$remote.mirror']?.last.toLowerCase();
    final mirrors =
        mirror != null &&
        !const {'false', 'no', 'off', '0', ''}.contains(mirror);
    final specs = config['remote.$remote.push'];
    final sendsOthers = specs == null
        ? config['push.default']?.last == 'matching'
        : specs.length > 1 ||
              !{'HEAD', '@', ?name, ?branch}.contains(
                specs.single.replaceFirst('+', '').split(':').first,
              );
    if (!mirrors && !sendsOthers) return null;
    switch (await resolveForcePush(r)) {
      case GitFailure(:final message):
        throw GitProcessException(const ['push'], 128, message);
      case GitSuccess(:final value):
        return [
          // Git sends a mirror whole, or not at all.
          if (mirrors) ...['-c', 'remote.$remote.mirror=false'],
          'push',
          '--progress',
          if (!value.hasUpstream) '--set-upstream',
          '--',
          value.remote,
          '$_heads${value.branch}:${value.ref}',
        ];
    }
  }

  Future<GitResult<ForcePushTarget>> resolveForcePush(
    RepoLocation r, {
    String? branch,
    String? to,
  }) => _git.guard(() async {
    GitFailure<ForcePushTarget> refuse(String reason) =>
        GitFailure(GitErrorKind.other, reason);
    final String? source;
    final String? sha;
    if (branch != null) {
      source = '$_heads$branch';
      sha = (await _runner.run(r.path, [
        'rev-parse',
        '--verify',
        '$source^{commit}',
      ])).trim();
    } else {
      final head = await _reader.head(r.path);
      source = head.branch;
      sha = head.sha;
    }
    if (source == null || !source.startsWith(_heads) || sha == null) {
      return refuse('You are not on a branch with commits.');
    }
    final name = source.substring(_heads.length);
    final config = await _config(r.path);
    final upstreamRemote = _upstreamRemote(config, name);
    final remote = to ?? _pushRemote(config, name);
    final upstream = config['branch.$name.merge']?.last;
    final String ref;
    if (to != null) {
      ref = source;
    } else if (config['remote.$remote.push'] case final specs?) {
      // Git answers only for refspecs that name both ends in full.
      final answer = (await _runner.run(r.path, [
        'for-each-ref',
        '--format=%(push:remoteref)',
        source,
      ])).trim();
      final sent = answer.isEmpty ? _sentTo(specs, name) : answer;
      if (sent == null) {
        return refuse('The push settings of "$remote" leave out "$name".');
      }
      ref = sent;
    } else {
      final sameRemote = remote == upstreamRemote;
      switch (config['push.default']?.last) {
        case 'nothing':
          return refuse('push.default is "nothing", so git pushes nothing.');
        case 'upstream' || 'tracking':
          if (!sameRemote || upstream == null) {
            return refuse('"$name" has no upstream on "$remote".');
          }
          ref = upstream;
        case 'current' || 'matching':
          ref = source;
        default:
          if (sameRemote && upstream != null && upstream != source) {
            return refuse(
              '"$name" follows "$upstream", which has another name. Set '
              'push.default to choose where it goes.',
            );
          }
          ref = source;
      }
    }
    final known = config.containsKey('remote.$remote.url');
    final tracking = _trackingRef(config, remote, ref);
    String? expected;
    if (tracking != null) {
      final result = await _git.capture(r.path, [
        'rev-parse',
        '--verify',
        '--quiet',
        '$tracking^{commit}',
      ]);
      if (result.exitCode == 0) expected = (result.stdout as String).trim();
    }
    return GitSuccess(
      ForcePushTarget(
        branch: name,
        sha: sha,
        remote: remote,
        urls: known
            ? const LineSplitter().convert(
                await _runner.run(r.path, [
                  'remote',
                  'get-url',
                  '--push',
                  '--all',
                  remote,
                ]),
              )
            : [remote],
        ref: ref,
        hasUpstream: upstream != null,
        tracking: expected == null ? null : tracking,
        expected: expected,
        named: branch != null,
        explicitRemote: to != null,
      ),
    );
  });

  Future<GitResult<UnknownCommits?>> checkForcePush(
    RepoLocation r,
    ForcePushTarget target,
  ) => _git.guard(() async {
    final named = target.named ? target.branch : null;
    switch (await resolveForcePush(
      r,
      branch: named,
      to: target.explicitRemote ? target.remote : null,
    )) {
      case GitFailure(:final kind, :final message, :final rawOutput):
        return GitFailure(kind, message, rawOutput);
      case GitSuccess(:final value) when value != target:
        return const GitFailure(
          GitErrorKind.other,
          'The branch or its push settings changed after you confirmed. '
          'Nothing was pushed.',
        );
      case GitSuccess():
        break;
    }
    final expected = target.expected;
    if (expected == null) return const GitSuccess(null);
    // What `--force-if-includes` checks; git ignores that option when the
    // expected commit is given. The history of a branch goes away with it, so
    // these commits can be the user's own.
    final had = await _runner.run(r.path, [
      'rev-list',
      '--walk-reflogs',
      '$_heads${target.branch}',
      '--',
    ]);
    final unknown = const LineSplitter().convert(
      await _runner.runWithStdin(
        r.path,
        [
          'rev-list',
          '--format=%h %s',
          '--ignore-missing',
          '--stdin',
        ],
        [
          expected,
          '^${target.sha}',
          for (final sha in const LineSplitter().convert(had).toSet()) '^$sha',
        ].map((line) => '$line\n').join(),
      ),
    );
    if (unknown.isEmpty) return const GitSuccess(null);
    // A line with the full id comes before each formatted one.
    return GitSuccess(
      UnknownCommits(unknown.length ~/ 2, [
        for (final (i, line) in unknown.take(10).indexed)
          if (i.isOdd) line,
      ]),
    );
  });

  Stream<GitProgress> forcePush(
    RepoLocation r,
    ForcePushTarget target, {
    AuthSpec? auth,
  }) => _runProgressStream(
    r.path,
    () => [
      'push',
      '--progress',
      '--force-with-lease=${target.ref}:${target.expected ?? ''}',
      '--',
      target.remote,
      '${target.sha}:${target.ref}',
    ],
    auth: auth,
    onSuccess: () async {
      if (target.hasUpstream) return;
      try {
        for (final (key, value) in [
          ('remote', target.remote),
          ('merge', target.ref),
        ]) {
          await _runner.run(r.path, [
            'config',
            '--local',
            'branch.${target.branch}.$key',
            value,
          ]);
        }
      } on GitProcessException catch (error) {
        // The push is done: it must not read as a failed one.
        appLog.w('git: could not set the upstream: ${error.stderr}');
      }
    },
    explain: (error) => error.contains('stale info')
        ? '"${target.destination}" on "${target.remote}" is not where this '
              'repository last saw it, so nothing was pushed. Fetch, look at '
              'the new commits and try again.'
        : error,
  );

  Stream<GitProgress> clone(
    String url,
    String destination, {
    AuthSpec? auth,
  }) {
    // A credential typed in the URL must reach neither the process list nor
    // the new repository's configuration.
    final (url: cleanUrl, auth: urlAuth) = splitUrlCredential(url);
    return _runProgressStream(
      '.',
      () {
        final args = [
          // Names the process that holds the index lock of the new folder.
          '-c',
          'core.lockfilePid=true',
          'clone',
          '--progress',
          '--',
          cleanUrl,
          destination,
        ];
        if (urlAuth != null && isPlainHttp(cleanUrl)) {
          throw GitProcessException(args, 128, plainHttpMessage);
        }
        return args;
      },
      auth: urlAuth ?? auth,
      url: cleanUrl,
      repoDir: destination,
    );
  }

  /// `git push <remote> --delete <branch>` with progress + in-app credential
  /// injection (deleting a remote branch is a push and needs auth). [remoteRef]
  /// is `<remote>/<branch>` (e.g. "origin/feature"). The server refuses when
  /// the branch is no longer at [sha].
  Stream<GitProgress> deleteRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  }) => _pushBranch(r, remoteRef, from: '', expected: sha, auth: auth);

  /// Creates [remoteRef] on the server again at [sha]. The server refuses when
  /// a branch with that name is there.
  Stream<GitProgress> restoreRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  }) => _pushBranch(r, remoteRef, from: sha, expected: '', auth: auth);

  /// Pushes [from], or a deletion when it is empty, over [expected].
  Stream<GitProgress> _pushBranch(
    RepoLocation r,
    String remoteRef, {
    required String from,
    required String expected,
    AuthSpec? auth,
  }) => _runProgressStream(
    r.path,
    () async {
      final target = await _git.remoteBranch(r, remoteRef);
      final ref = '$_heads${target.branch}';
      return [
        'push',
        '--progress',
        '--force-with-lease=$ref:$expected',
        '--',
        target.remote,
        '$from:$ref',
      ];
    },
    auth: auth,
  );

  Future<_Config> _config(
    String folder, [
    List<String> source = const [],
  ]) async {
    final config = <String, List<String>>{};
    final out = await _runner.run(folder, [
      ...['config', ...source, '--list', '-z'],
    ]);
    for (final record in out.split('\x00')) {
      if (record.isEmpty) continue;
      final end = record.indexOf('\n');
      // A name without a value stands for true.
      final key = end < 0 ? record : record.substring(0, end);
      config
          .putIfAbsent(key, () => [])
          .add(end < 0 ? 'true' : record.substring(end + 1));
    }
    return config;
  }

  String _upstreamRemote(_Config config, String? branch) =>
      config['branch.$branch.remote']?.last ?? _defaultRemote(config);

  /// The remote a push of the local [branch] goes to.
  String _pushRemote(_Config config, String? branch) =>
      config['branch.$branch.pushremote']?.last ??
      config['remote.pushdefault']?.last ??
      _upstreamRemote(config, branch);

  /// Where the push [specs] send the local [branch]; null when they do not.
  static String? _sentTo(List<String> specs, String branch) {
    final ref = '$_heads$branch';
    // What "*" stands for in [pattern], or null when it leaves the branch out.
    String? matched(String pattern) {
      final star = pattern.indexOf('*');
      if (star < 0) {
        final names = {ref, 'heads/$branch', branch, 'HEAD', '@'};
        return names.contains(pattern) ? '' : null;
      }
      final (before, after) = (
        pattern.substring(0, star),
        pattern.substring(star + 1),
      );
      return ref.length >= before.length + after.length &&
              ref.startsWith(before) &&
              ref.endsWith(after)
          ? ref.substring(before.length, ref.length - after.length)
          : null;
    }

    if (specs.any(
      (s) => s.startsWith('^') && matched(s.substring(1)) != null,
    )) {
      return null;
    }
    for (final spec in specs) {
      final [from, ...to] = spec.replaceFirst('+', '').split(':');
      // ":" sends each branch under its own name.
      if (from.isEmpty && to.firstOrNull == '') return ref;
      final star = matched(from);
      if (star == null) continue;
      if (to.isEmpty) return ref;
      final target = to.first.replaceFirst('*', star);
      return target.startsWith('refs/') ? target : '$_heads$target';
    }
    return null;
  }

  Future<GitResult<String>> pushRemote(RepoLocation r) => _git.guard(() async {
    final config = await _config(r.path);
    final branch = (await _reader.head(r.path)).branch;
    final remote = _pushRemote(config, branch?.replaceFirst(_heads, ''));
    // The branch follows one of this repository, so no server is named.
    return GitSuccess(remote == '.' ? _defaultRemote(config) : remote);
  });

  /// The remote git uses when nothing names one.
  String _defaultRemote(_Config config) {
    final remotes = [
      for (final key in config.keys)
        if (key.startsWith('remote.') && key.endsWith('.url'))
          key.substring('remote.'.length, key.length - '.url'.length),
    ];
    return remotes.length == 1 ? remotes.single : 'origin';
  }

  /// The local ref that follows [ref] of [remote], by its fetch settings.
  String? _trackingRef(_Config config, String remote, String ref) {
    for (final spec in config['remote.$remote.fetch'] ?? const <String>[]) {
      if (spec.startsWith('^')) continue;
      final parts = (spec.startsWith('+') ? spec.substring(1) : spec).split(
        ':',
      );
      if (parts.length != 2 || parts[1].isEmpty) continue;
      final [from, to] = parts;
      final star = from.indexOf('*');
      if (star < 0) {
        if (from == ref) return to;
        continue;
      }
      final before = from.substring(0, star);
      final after = from.substring(star + 1);
      if (ref.length >= before.length + after.length &&
          ref.startsWith(before) &&
          ref.endsWith(after)) {
        return to.replaceFirst(
          '*',
          ref.substring(before.length, ref.length - after.length),
        );
      }
    }
    return null;
  }

  /// Runs the command [buildArgs] gives. Cancelling the subscription ends the
  /// command with everything it started, and completes once they have ended
  /// and [onStopped] has run.
  Stream<GitProgress> _runProgressStream(
    String cwd,
    FutureOr<List<String>> Function() buildArgs, {
    AuthSpec? auth,
    String? url,
    String? repoDir,
    Future<void> Function()? onSuccess,
    String Function(String error)? explain,
    void Function()? onStopped,
  }) {
    final out = StreamController<GitProgress>();
    Process? running;
    Future<void>? finished;
    var cancelled = false;

    Future<void> run() async {
      final args = await buildArgs();
      final host = _runner.hostEnvironment;
      final helper = CredentialHelper.setup(auth, url: url, host: host);
      // The helper's `-c key=value` overrides must come before the subcommand.
      final effectiveArgs = [...helper.extraArgs, ...args];
      appLog.d(
        'git[progress] auth=${auth?.runtimeType ?? 'none'} '
        'env_keys=${helper.env.keys.toList()} '
        'cmd: git ${redactSecrets(effectiveArgs.join(' '))}',
      );
      if (cancelled) return;
      final proc = await _runner.start(
        cwd,
        effectiveArgs,
        environment: helper.env,
      );
      running = proc;
      if (cancelled) await _runner.stop(proc, repoDir: repoDir ?? cwd);
      final stderrBuf = StringBuffer();
      // Both pipes close only when every process that writes to them ended.
      await (
        proc.stdout.drain<void>(),
        proc.stderr
            .transform(gitOutputDecoder)
            .transform(const LineSplitter())
            .forEach((line) {
              final parsed = GitProgressParser.parse(line);
              if (parsed == null) {
                // Usually error messages: kept for the exception in case the
                // process exits non-zero.
                stderrBuf.writeln(line);
              } else if (!cancelled) {
                out.add(parsed);
              }
            }),
      ).wait;
      final exit = await proc.exitCode;
      running = null;
      if (cancelled) {
        onStopped?.call();
        return;
      }
      if (exit != 0) {
        final stderr = redactSecrets(stderrBuf.toString().trim());
        appLog.w('git[progress] exit=$exit stderr=$stderr');
        throw GitProcessException(
          effectiveArgs,
          exit,
          CredentialHelper.explainPassphrase(auth, stderr, host: host) ??
              explain?.call(stderr) ??
              stderr,
        );
      }
      appLog.d('git[progress] exit=0');
      await onSuccess?.call();
    }

    out
      ..onListen = () {
        finished = run()
            .catchError((Object error, StackTrace stack) {
              if (!cancelled) out.addError(error, stack);
            })
            .whenComplete(() => unawaited(out.close()));
      }
      ..onCancel = () async {
        if (out.isClosed) return;
        cancelled = true;
        final proc = running;
        if (proc != null) await _runner.stop(proc, repoDir: repoDir ?? cwd);
        // A process that detached itself can keep the pipes open for good.
        await finished?.timeout(const Duration(seconds: 10), onTimeout: () {});
      };
    return out.stream;
  }
}
