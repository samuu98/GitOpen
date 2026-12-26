import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:gitopen/application/git/bisect_state.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_worktree_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

/// Bisect CLI commands and readback. Git owns the state in the worktree gitdir.
final class GitCliBisect {
  GitCliBisect(GitProcessRunner runner)
    : _runner = runner,
      _results = GitResultRunner(runner);

  final GitProcessRunner _runner;
  final GitResultRunner _results;

  static const _probe = IoGitDirProbe();

  Future<GitResult<void>> start(
    RepoLocation repo,
    String bad,
    String good,
  ) => _results.guard(() async {
    if (_probe.fileExists(repo, 'BISECT_START')) {
      return const GitFailure(
        GitErrorKind.other,
        'A bisect is already in progress. End it first.',
      );
    }
    // Resolve user text to a commit before passing it to bisect, so a ref
    // beginning with '-' cannot be interpreted as a bisect option.
    final goodSha = (await _runner.run(repo.path, [
      'rev-parse',
      '--verify',
      '--end-of-options',
      '$good^{commit}',
    ])).trim();
    final badSha = (await _runner.run(repo.path, [
      'rev-parse',
      '--verify',
      '--end-of-options',
      '$bad^{commit}',
    ])).trim();
    var under = false;
    try {
      final started = await _bisect(repo, [
        'start',
        ..._ownStart,
        badSha,
        goodSha,
      ]);
      final result = started is GitFailure<void> ? started : await _go(repo);
      under = result is GitSuccess<void>;
      return result;
    } finally {
      // Without a move, HEAD never left the branch.
      if (!under) await _bisect(repo, ['reset', 'HEAD']);
    }
  });

  Future<GitResult<void>> good(RepoLocation repo) => _step(repo, 'good');

  Future<GitResult<void>> bad(RepoLocation repo) => _step(repo, 'bad');

  Future<GitResult<void>> skip(RepoLocation repo) => _step(repo, 'skip');

  Future<GitResult<void>> reset(RepoLocation repo) => _results.guard(() async {
    final from = await _file(repo, 'BISECT_START');
    if (!from.existsSync() || await _leavesFiles(repo)) {
      return _bisect(repo, ['reset']);
    }
    // The name of a branch, or the commit HEAD was at.
    final name = from.readAsStringSync().trim();
    final branch = await _runner.capture(repo.path, [
      'rev-parse',
      '--verify',
      '--quiet',
      'refs/heads/$name',
    ]);
    final back = await _moveTo(
      repo,
      branch.exitCode == 0 ? 'refs/heads/$name' : name,
      ['--ignore-other-worktrees', name],
    );
    return back is GitFailure<void> ? back : _bisect(repo, ['reset', 'HEAD']);
  });

  Future<GitResult<void>> _bisect(RepoLocation repo, List<String> args) =>
      _results.runVoid(repo, ['-c', 'core.editor=true', 'bisect', ...args]);

  /// Marks the commit HEAD is at with [term] and goes to the next one. When
  /// that cannot be, takes the mark back.
  Future<GitResult<void>> _step(RepoLocation repo, String term) =>
      _results.guard(() async {
        if (await _leavesFiles(repo)) return _bisect(repo, [term]);
        final log = await _file(repo, 'BISECT_LOG');
        final said = log.readAsBytesSync();
        final marks = await _marks(repo);
        await _runner.run(repo.path, [
          'update-ref',
          '--no-deref',
          _next,
          'HEAD',
        ]);
        var keep = false;
        try {
          final marked = await _bisect(repo, [term]);
          if (marked is GitFailure<void>) {
            keep = true;
            return marked;
          }
          final result = await _go(repo);
          keep = result is GitSuccess<void>;
          return result;
        } finally {
          if (!keep) {
            final now = await _marks(repo);
            await _runner.runWithStdin(
              repo.path,
              ['update-ref', '--stdin'],
              [
                for (final MapEntry(key: ref, value: sha) in now.entries)
                  if (marks[ref] == null)
                    'delete $ref $sha\n'
                  else if (marks[ref] != sha)
                    'update $ref ${marks[ref]} $sha\n',
              ].join(),
            );
            log.writeAsBytesSync(said);
          }
          await _forgetNext(repo);
        }
      });

  /// Where git keeps the commit to test when it leaves the files alone. The
  /// app moves there by itself, since git would write over ignored files.
  static const _next = 'BISECT_HEAD';

  /// How the app starts a bisect. The names of the marks are the usual ones,
  /// given only because git logs them: nobody types them, so the log tells the
  /// bisects of the app from those of a terminal.
  static const _ownStart = [
    '--no-checkout',
    '--term-bad=bad',
    '--term-good=good',
  ];

  /// Whether this bisect never moves the files, started so in a terminal. When
  /// the app ended in the middle of a step, [_next] is left behind and says
  /// nothing: HEAD is still the commit to test.
  Future<bool> _leavesFiles(RepoLocation repo) async {
    if (!_probe.fileExists(repo, _next)) return false;
    final log = await _file(repo, 'BISECT_LOG');
    if (!log.existsSync()) return false;
    final start = const LineSplitter()
        .convert(latin1.decode(log.readAsBytesSync()))
        .firstWhere(
          (line) => line.startsWith('git bisect start'),
          orElse: () => '',
        );
    return start.contains("'--no-checkout'") &&
        !start.contains([for (final arg in _ownStart) "'$arg'"].join(' '));
  }

  Future<void> _forgetNext(RepoLocation repo) =>
      _runner.run(repo.path, ['update-ref', '--no-deref', '-d', _next]);

  Future<GitResult<void>> _go(RepoLocation repo) async {
    final next = (await _runner.run(repo.path, [
      'rev-parse',
      '--verify',
      _next,
    ])).trim();
    if (next != await _results.head(repo)) {
      final moved = await _moveTo(repo, next, ['--detach', next]);
      if (moved is GitFailure<void>) return moved;
    }
    await _forgetNext(repo);
    return const GitSuccess(null);
  }

  Future<GitResult<void>> _moveTo(
    RepoLocation repo,
    String target,
    List<String> args,
  ) async {
    final ignored = await ignoredWhereAdded(
      _runner,
      repo.path,
      'HEAD',
      target,
    );
    if (ignored.isNotEmpty) {
      return ignoredFilesFailure(ignored, 'Move or rename them first.');
    }
    return _results.runVoid(repo, [
      'checkout',
      '--quiet',
      '--no-overwrite-ignore',
      ...args,
      '--',
    ]);
  }

  Future<File> _file(RepoLocation repo, String name) async {
    final dirs = await WorktreeSnapshotReader(_runner).gitDirs(repo.path);
    return File(p.join(dirs.own, name));
  }

  /// What was said of which commit so far.
  Future<Map<String, String>> _marks(RepoLocation repo) async => {
    for (final line in const LineSplitter().convert(
      await _runner.run(repo.path, [
        'for-each-ref',
        '--format=%(refname) %(objectname)',
        'refs/bisect',
      ]),
    ))
      line.split(' ').first: line.split(' ').last,
  };

  Future<BisectState?> state(RepoLocation repo) async {
    if (!_probe.fileExists(repo, 'BISECT_LOG') &&
        !_probe.fileExists(repo, 'BISECT_START')) {
      return null;
    }
    CommitSha? bad;
    final good = <CommitSha>[];
    for (final MapEntry(key: ref, value: sha) in (await _marks(repo)).entries) {
      if (ref == 'refs/bisect/bad') {
        bad = CommitSha(sha);
      } else if (ref.startsWith('refs/bisect/good-')) {
        good.add(CommitSha(sha));
      }
    }
    if (bad == null) return null;
    final candidate = CommitSha(
      (await _runner.run(
        repo.path,
        ['rev-parse', if (await _leavesFiles(repo)) _next else 'HEAD'],
      )).trim(),
    );
    final log = await _runner.run(repo.path, ['bisect', 'log']);
    final match = RegExp(
      r'^# first bad commit: \[([0-9a-f]{40}(?:[0-9a-f]{24})?)\]',
      multiLine: true,
    ).firstMatch(log);
    final count = int.parse(
      (await _runner.run(repo.path, [
        'rev-list',
        '--count',
        bad.value,
        for (final sha in good) '^${sha.value}',
      ])).trim(),
    );
    // Older git does not log the result; one commit left between the bounds
    // is the first bad one.
    final firstBad = match != null
        ? CommitSha(match.group(1)!)
        : count == 1
        ? bad
        : null;
    final subject = (await _runner.run(
      repo.path,
      [
        ...['show', '-s', '--encoding=UTF-8', '--format=%s'],
        (firstBad ?? candidate).value,
      ],
    )).trim();
    final stepsLeft = firstBad != null || count <= 1
        ? 0
        : (math.log(count) / math.ln2).ceil();
    return BisectState(
      candidate: candidate,
      subject: subject,
      good: good,
      bad: bad,
      stepsLeft: stepsLeft,
      firstBad: firstBad,
    );
  }
}
