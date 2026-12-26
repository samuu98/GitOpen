import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/commit_addition.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_cli_log_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_status_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_worktree_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

/// Ends a rebase step before it runs anything.
final class _Refused implements Exception {
  const _Refused(this.failure);
  _Refused.because(String message)
    : failure = GitFailure(GitErrorKind.invalidArgument, message);
  final GitFailure<Never> failure;
}

const _rebaseInProgress = GitFailure<Never>(
  GitErrorKind.other,
  'A rebase is already in progress. Continue or abort it first.',
);

/// The [message] git prepared for a stopped commit, without the block about
/// the files that were in conflict: git comments it out, but with a character
/// the message can use too.
List<int> withoutConflictList(List<int> message) => latin1.encode(
  latin1
      .decode(message)
      .replaceFirst(
        RegExp(
          r'(^(\S+) -+ >8 -+\n(\2 .*\n)*)?^(\S+) Conflicts:\n(\4\t.*(\n|$))+\s*$',
          multiLine: true,
        ),
        '',
      ),
);

/// Commits to replay on `onto`, oldest first, and the lines to replay them by.
/// Without `onto`, they are the whole history.
typedef _Plan = ({String? onto, List<String> commits, List<String> todo});

/// The conflict-bearing sequencing commands (merge, rebase, cherry-pick,
/// revert) plus their abort/continue flow control and the merge preview.
/// These capture stdout+stderr (git reports CONFLICT on stdout) and map the
/// outcome to the typed `*Outcome` variants.  Moved verbatim from
/// `GitCliWriteOperations`.
final class GitCliSequencerWriter {
  GitCliSequencerWriter(this._git);
  final GitResultRunner _git;

  /// The refusal when ignored files are where [target] would write others.
  /// [written], the arguments of a diff, gives what the action writes: the rest
  /// of [target] stays out of the worktree. Asked only when there is a file.
  Future<GitFailure<Never>?> _refusal(
    RepoLocation r,
    String target,
    List<String> written,
    String again,
  ) async {
    final List<String> ignored;
    try {
      ignored = await ignoredWhereAdded(_git.runner, r.path, 'HEAD', target);
    } on GitProcessException {
      // The action says what is wrong with it. The first commit has nothing
      // before it, so its revert writes nothing.
      return null;
    }
    if (ignored.isEmpty) return null;
    final [command, ...revisions] = written;
    final paths = (await _git.runner.run(r.path, [
      command,
      '-r',
      '-z',
      '--name-only',
      '--no-renames',
      '--diff-filter=d',
      ...revisions,
      '--',
    ])).split('\x00').where((path) => path.isNotEmpty);
    final inTheWay = await ignoredInTheWay(_git.runner, r.path, paths);
    return inTheWay.isEmpty
        ? null
        : ignoredFilesFailure(inTheWay, 'Move them away and $again again.');
  }

  /// What a rebase writes when it starts from [onto] and makes [commits] again:
  /// every path they change, and the ignored files in the way of it. Without
  /// [onto], they are the whole history. All are full commit ids.
  Future<({List<String> changed, List<String> ignored})> _replay(
    RepoLocation r,
    String? onto,
    String head,
    Iterable<String> commits,
  ) async {
    final out = await _git.runner.runWithStdin(
      r.path,
      [
        'diff-tree',
        '--stdin',
        '-r',
        '-z',
        '--root',
        '--name-status',
        '--no-renames',
      ],
      [
        // A second commit on the line stands for the parent of the first.
        if (onto != null) '$onto $head\n',
        for (final commit in commits) '$commit\n',
      ].join(),
    );
    final start = <String>{};
    final written = <String>{};
    final removed = <String>{};
    var commit = '';
    final fields = out.split('\x00');
    for (var i = 0; i < fields.length - 1; i++) {
      if (fields[i].length > 1) {
        commit = fields[i];
        continue;
      }
      final status = fields[i];
      final path = fields[++i];
      if (commit == onto) {
        if (status == 'A') start.add(path);
      } else {
        (status == 'D' ? removed : written).add(path);
      }
    }
    return (
      changed: {...written, ...removed}.toList(),
      // What HEAD tracks is no ignored file. The commits write another path
      // only when one of them takes it away again.
      ignored: await ignoredInTheWay(_git.runner, r.path, {
        ...start,
        ...written.intersection(removed),
      }),
    );
  }

  static GitFailure<Never> _inTheWayOfRebase(List<String> ignored) =>
      ignoredFilesFailure(ignored, 'Move them away and rebase again.');

  Future<GitResult<MergeOutcome>> merge(
    RepoLocation r,
    String ref, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
  }) => _git.guard(() async {
    final args = <String>['merge'];
    switch (strategy) {
      case MergeStrategy.defaultStrategy:
        break;
      case MergeStrategy.noFF:
        args.add('--no-ff');
      case MergeStrategy.squash:
        // `--squash` implies `--no-commit`; pair with `--ff` so git never
        // creates a merge commit, only updates the index.
        args.addAll(['--squash', '--ff']);
      case MergeStrategy.noCommit:
        args.addAll(['--no-ff', '--no-commit']);
    }
    final refusal = await _refusal(r, ref, ['diff', 'HEAD...$ref'], 'merge');
    if (refusal != null) return refusal;
    args.addAll(['--', await _git.nameOf(r, ref)]);
    // Capture stdout+stderr so both can be inspected on failure.
    final result = await _git.capture(r.path, args);
    final out = result.stdout.toString();
    final err = result.stderr.toString();
    if (result.exitCode == 0) {
      if (out.contains('Already up to date')) {
        return const GitSuccess(MergeUpToDate());
      }
      // Squash and no-commit leave changes staged without creating a commit.
      if (strategy == MergeStrategy.squash ||
          strategy == MergeStrategy.noCommit) {
        return const GitSuccess(MergeStaged());
      }
      final ff = out.contains('Fast-forward');
      final head = await _git.head(r);
      if (ff) return GitSuccess(MergeFastForward(CommitSha(head)));
      return GitSuccess(MergeMerged(CommitSha(head)));
    }
    // Check for conflict in both stdout and stderr
    final combined = out + err;
    if (combined.contains('CONFLICT') ||
        combined.contains('Automatic merge failed')) {
      return GitSuccess(MergeConflict(await _git.listUnmergedPaths(r)));
    }
    final exc = GitProcessException(args, result.exitCode, err);
    return GitFailure(_git.classify(exc), err, err);
  });

  Future<GitResult<void>> mergeAbort(RepoLocation r) =>
      _git.runVoid(r, ['merge', '--abort']);

  /// Concludes a conflicted merge the user has resolved and staged.
  ///
  /// `git merge --continue` accepts NO other arguments — passing `--no-edit`
  /// (which `cherry-pick`/`revert --continue` do accept) makes git bail out
  /// with "fatal: --continue expects no arguments", leaving the user stuck on
  /// the conflict panel. It does open the commit-message editor though, and
  /// the shared runner supplies a no-op editor.
  Future<GitResult<CommitSha>> mergeContinue(RepoLocation r, AuthSpec? auth) =>
      _git.runThenHead(r, ['merge', '--continue'], auth: auth);

  Future<GitResult<MergePreview>> previewMerge(
    RepoLocation r,
    String ref,
  ) => _git.guard(() async {
    // `git merge-tree --write-tree` is the modern (git 2.38+) dry-run form:
    // exits 0 on a clean merge, 1 on conflict, >1 on usage/error. With
    // `--name-only`, conflicted paths are printed after the tree OID and a
    // blank line.
    final head = await _git.head(r);
    final result = await _git.capture(
      r.path,
      [
        'merge-tree',
        '--write-tree',
        '--name-only',
        '-z',
        '--no-messages',
        '--',
        head,
        ref,
      ],
    );
    if (result.exitCode == 0) return const GitSuccess(MergePreviewClean());
    if (result.exitCode == 1) {
      final lines = (result.stdout as String).split('\x00');
      // First token is the conflicted tree OID; the rest are paths.
      final paths = lines.length > 1
          ? lines.sublist(1).where((line) => line.isNotEmpty).toList()
          : const <String>[];
      return GitSuccess(MergePreviewConflicts(paths));
    }
    final err = result.stderr.toString();
    final exc = GitProcessException(['merge-tree'], result.exitCode, err);
    return GitFailure(_git.classify(exc), err, err);
  });

  Future<GitResult<List<String>>> rebasePaths(
    RepoLocation r,
    String onto,
    HistoryState expected, {
    required bool scripted,
  }) => _guard(() async {
    if (await readHistory(_git.runner, r) != expected) return historyChanged;
    final head = expected.head.value;
    final commits = await _git.runner.run(r.path, [
      'rev-list',
      '--end-of-options',
      '$onto..$head',
      '--',
    ]);
    if (scripted) {
      return GitSuccess(await readChangedPaths(_git.runner, r.path, commits));
    }
    final start = (await _git.runner.run(r.path, [
      'rev-parse',
      '--verify',
      '--end-of-options',
      '$onto^{commit}',
    ])).trim();
    final replay = await _replay(
      r,
      start,
      head,
      const LineSplitter().convert(commits),
    );
    if (replay.ignored.isNotEmpty) {
      final merges = await _git.runner.run(r.path, [
        ...['rev-list', '--merges', '--max-count=1', '$start..$head', '--'],
      ]);
      // Otherwise the branch is up to date, and git leaves it as it is.
      if (merges.isNotEmpty || !await isAncestor(_git, r, start, head)) {
        return _inTheWayOfRebase(replay.ignored);
      }
    }
    return GitSuccess(replay.changed);
  });

  Future<GitResult<RebaseOutcome>> rebase(
    RepoLocation r,
    String upstream,
    HistoryState expected,
    String? point,
    OnRebaseEnded? onEnded,
  ) => _guard(() async {
    var kept = false;
    try {
      final gitDir = await _gitDir(r);
      if (rebaseFolder(gitDir) != null) return _rebaseInProgress;
      if (await readHistory(_git.runner, r) != expected) return historyChanged;
      final args = ['rebase', '--', await _git.nameOf(r, upstream)];
      final result = await _git.capture(r.path, args);
      final out = result.stdout.toString();
      final err = result.stderr.toString();
      if (rebaseFolder(gitDir) case final folder?) {
        kept = true;
        if (point != null) RebaseNotes.keepPoint(folder, point);
      }
      if (result.exitCode == 0) {
        if (out.contains('is up to date') || out.contains('up to date')) {
          return const GitSuccess(RebaseUpToDate());
        }
        final head = await _git.head(r);
        return GitSuccess(RebaseApplied(CommitSha(head)));
      }
      final combined = out + err;
      if (combined.contains('CONFLICT') ||
          combined.contains('could not apply') ||
          combined.contains('Resolve all conflicts')) {
        return GitSuccess(RebaseConflict(await _git.listUnmergedPaths(r)));
      }
      final exc = GitProcessException(args, result.exitCode, err);
      return GitFailure(_git.classify(exc), err, err);
    } finally {
      if (!kept) onEnded?.call(RebaseEnd(point: point));
    }
  });

  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    RebaseStart start,
    List<RebaseTodoEntry> plan,
    String? point,
    OnRebaseEnded? onEnded,
  ) => _scriptedRebase(
    r,
    start.history,
    point,
    onEnded,
    messages: plannedMessages(plan),
    interactiveHead: start.history.head.value,
    plan: () async {
      if (validateRebasePlan(plan) case final error?) {
        throw _Refused.because(error);
      }
      final commits = await _linearRange(r, start.onto.value);
      if (commits.join(' ') != start.commits.map((c) => c.value).join(' ')) {
        throw const _Refused(historyChanged);
      }
      final planned = [for (final entry in plan) entry.sha.value]..sort();
      if (planned.join(' ') != ([...commits]..sort()).join(' ')) {
        throw _Refused.because('The plan must list every commit exactly once.');
      }
      for (final entry in plan) {
        if (entry.action == RebaseTodoAction.reword) {
          await _checkReadable(r, entry.sha);
        }
      }
      return (
        onto: start.onto.value,
        commits: commits,
        // Oldest-first, as git writes its own list. A drop is spelled out, so
        // `rebase.missingCommitsCheck` has nothing to object to.
        todo: [
          for (final entry in plan) '${entry.action.name} ${entry.sha.value}',
        ],
      );
    },
  );

  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
    HistoryState expected,
    String? point,
    OnRebaseEnded? onEnded,
  ) => _scriptedRebase(
    r,
    expected,
    point,
    onEnded,
    messages: [PlannedMessage(sha, message)],
    plan: () async {
      await _checkReadable(r, sha);
      return _from(r, sha, 'reword');
    },
  );

  Future<GitResult<RebaseOutcome>> editAtCommit(
    RepoLocation r,
    CommitSha sha,
    HistoryState expected,
    String? point,
    OnRebaseEnded? onEnded,
  ) => _scriptedRebase(
    r,
    expected,
    point,
    onEnded,
    messages: const [],
    plan: () => _from(r, sha, 'edit'),
  );

  Future<GitResult<Addition>> readAdditionTo(
    RepoLocation r,
    CommitSha target,
  ) => _guard(() => readAddition(_git.runner, r, target));

  Future<GitResult<RebaseOutcome>> addToCommit(
    RepoLocation r,
    Addition addition,
    String? point,
    OnRebaseEnded? onEnded, {
    required bool sign,
  }) async {
    final Addition(:target, :history, :onto, :commits) = addition;
    var started = false;
    var waits = false;
    RebaseEnd? ended;
    final result = await _guard<RebaseOutcome>(() async {
      if (await readHistory(_git.runner, r) != history) return historyChanged;
      if (await readStaged(_git.runner, r.path) != addition.staged) {
        throw _Refused.because('What is taken changed: try again.');
      }
      // Refuse before even a failed fixup would put the old bytes back.
      final ignored = await ignoredInTheWay(
        _git.runner,
        r.path,
        addition.paths,
      );
      if (ignored.isNotEmpty && !await _savedForAddition(r, point, ignored)) {
        return _inTheWayOfRebase(ignored);
      }
      final args = ['commit', if (sign) '-S', '--fixup=${target.value}'];
      started = true;
      final made = await _git.capture(r.path, args);
      if (made.exitCode != 0) {
        throw GitProcessException(
          args,
          made.exitCode,
          // A hook can explain itself on either.
          '${made.stderr}${made.stdout}',
        );
      }
      final added = await _git.head(r);
      waits = true;
      final result = await _scriptedRebase(
        r,
        HistoryState(
          worktree: history.worktree,
          branch: history.branch,
          head: CommitSha(added),
        ),
        point,
        (end) => ended = end,
        messages: const [],
        added: added,
        sign: sign,
        plan: () async => (
          onto: onto?.value,
          commits: [for (final commit in commits) commit.value, added],
          // The list `--autosquash` would make, by commit and not by subject:
          // another commit can have the same one.
          todo: [
            'pick ${target.value}',
            'fixup $added',
            for (final commit in commits.skip(1)) 'pick ${commit.value}',
          ],
        ),
      );
      if (result case GitSuccess(value: RebaseApplied(newHead: final head))) {
        // A change the target already has makes no difference there, and the
        // commits after it take it away again.
        final trees = await _git.runner.run(r.path, [
          'rev-parse',
          '${head.value}^{tree}',
          '$added^{tree}',
        ]);
        if (const LineSplitter().convert(trees).toSet().length > 1) {
          throw _Refused.because(additionLost(target));
        }
      }
      if (result case GitFailure(
        :final kind,
        :final rawOutput?,
      ) when ended == null) {
        final aborted = await _nextStep(r, 'abort', (end) => ended = end);
        return GitFailure(
          kind,
          aborted is GitSuccess
              ? rawOutput
              : '$rawOutput\nThe rebase could not be aborted: abort it in the '
                    'banner above.',
          rawOutput,
        );
      }
      return result;
    });
    if (!waits || ended != null) {
      onEnded?.call(
        RebaseEnd(
          point: point,
          // Refused before it began: what changed meanwhile is somebody else's.
          putBack: !started
              ? null
              : result is GitSuccess
              ? PutBack.bytes
              : PutBack.all,
          stashed: ended?.stashed ?? false,
        ),
      );
    }
    return result;
  }

  /// Runs [verb] on [sha] and picks every commit after it.
  Future<_Plan> _from(RepoLocation r, CommitSha sha, String verb) async {
    final [_, ...parents] = (await _git.runner.run(r.path, [
      'rev-list',
      '--parents',
      '--max-count=1',
      sha.value,
    ])).trim().split(' ');
    if (parents.length != 1) {
      throw _Refused.because(
        parents.isEmpty
            ? '${sha.short()} is the first commit, so there is nothing to '
                  'replay it on.'
            : '${sha.short()} is a merge, and replaying it would undo the '
                  'merge.',
      );
    }
    final commits = await _linearRange(r, parents.single);
    if (commits.firstOrNull != sha.value) {
      throw _Refused.because(
        '${sha.short()} is not in the history of the current branch.',
      );
    }
    return (
      onto: parents.single,
      commits: commits,
      todo: [
        '$verb ${sha.value}',
        for (final commit in commits.skip(1)) 'pick $commit',
      ],
    );
  }

  /// The commits in `onto..HEAD`, oldest first. A merge cannot be replayed.
  Future<List<String>> _linearRange(RepoLocation r, String onto) async {
    final lines = const LineSplitter().convert(
      await _git.runner.run(r.path, [
        'rev-list',
        '--reverse',
        '--parents',
        '$onto..HEAD',
        '--',
      ]),
    );
    final commits = <String>[];
    for (final line in lines) {
      final [commit, ...parents] = line.split(' ');
      if (parents.length > 1) {
        throw _Refused.because(
          'The merge ${CommitSha(commit).short()} is among the commits to '
          'replay, and replaying it would undo the merge.',
        );
      }
      commits.add(commit);
    }
    return commits;
  }

  Future<void> _checkReadable(RepoLocation r, CommitSha sha) async {
    try {
      await readEditableCommitMessage(_git.runner, r, sha);
    } on FormatException {
      throw _Refused.because(
        'Could not read the original commit message as UTF-8.',
      );
    }
  }

  /// Runs an interactive rebase with the todo list of [plan] in the place of
  /// the one git generates, and [messages] in the place of the ones it
  /// proposes.
  Future<GitResult<RebaseOutcome>> _scriptedRebase(
    RepoLocation r,
    HistoryState expected,
    String? point,
    OnRebaseEnded? onEnded, {
    required List<PlannedMessage> messages,
    required Future<_Plan> Function() plan,
    String? interactiveHead,
    String? added,
    bool sign = false,
  }) => _guard(() async {
    final folder = await Directory.systemTemp.createTemp('gitopen-rebase-');
    final stage = RebaseStage(folder);
    int? rewritten;
    var kept = false;
    var stashed = false;
    try {
      final gitDir = await _gitDir(r);
      if (rebaseFolder(gitDir) != null) return _rebaseInProgress;
      final (:onto, :commits, :todo) = await plan();
      await _checkReplay(
        r,
        onto,
        expected.head.value,
        commits,
        todo,
        additionPoint: added == null ? null : point,
      );
      final comment = commentCharFor([
        await _git.runner.run(r.path, [
          'log',
          '--encoding=UTF-8',
          '--format=%B',
          if (onto == null) 'HEAD' else '$onto..HEAD',
          '--',
        ]),
        for (final message in messages) message.text,
      ]);
      if (comment == null) {
        throw _Refused.because(
          'These messages use every character Git could mark comments with.',
        );
      }
      final cleanup = await _git.capture(r.path, [
        'config',
        '--get',
        'commit.cleanup',
      ]);
      stage.write(
        gitDir: gitDir,
        branch: expected.branch,
        commits: commits,
        todo: todo.map((line) => '$line\n').join(),
        comment: comment,
        ownCleanup: cleanup.exitCode == 0,
        messages: messages,
        point: point,
        interactiveHead: interactiveHead,
        added: added,
      );
      if (await readHistory(_git.runner, r) != expected) return historyChanged;

      final args = [
        ...stage.config,
        // `--no-update-refs` needs git 2.38, which brought this setting.
        '-c',
        'rebase.updateRefs=false',
        'rebase',
        '-i',
        // None of the user's settings may add, drop or move a commit, or
        // another branch.
        '--no-fork-point',
        '--no-autosquash',
        if (added == null) '--no-autostash' else '--autostash',
        '--no-rebase-merges',
        '--reapply-cherry-picks',
        '--keep-empty',
        if (added != null) '--empty=drop',
        if (sign) '--gpg-sign',
        if (onto == null) '--root' else ...['--', onto],
      ];
      final result = await _git.capture(
        r.path,
        args,
        environment: stage.environment,
      );
      final out = result.stdout.toString();
      final err = result.stderr.toString();
      stashed = added != null && await _isStashed(r, added);
      if (stage.refused) return historyChanged;
      final exc = GitProcessException(args, result.exitCode, err);
      final rebase = stage.accepted ? rebaseFolder(gitDir) : null;
      if (rebase != null && nothingDone(rebase)) {
        final aborted = await _git.capture(r.path, ['rebase', '--abort']);
        kept = rebaseFolder(gitDir) != null;
        final back = await readHistory(_git.runner, r) == expected;
        return GitFailure(
          _git.classify(exc),
          back
              ? exc.stderr
              : '${exc.stderr}\nThe branch could not be put back where it '
                    'was: ${aborted.stderr}',
          err,
        );
      }
      if (rebase != null) {
        kept = true;
        await _settle(r, gitDir);
        if (result.exitCode == 0) {
          return const GitSuccess(RebaseStoppedForEdit());
        }
        final unmerged = await _git.listUnmergedPaths(r);
        if (unmerged.isNotEmpty) return GitSuccess(RebaseConflict(unmerged));
        return GitFailure(
          _git.classify(exc),
          'The rebase stopped before the end. Continue it when this is '
          'solved, or abort it.\n${exc.stderr}',
          err,
        );
      }
      if (result.exitCode != 0) {
        return GitFailure(_git.classify(exc), exc.stderr, err);
      }
      if (interactiveHead != null) {
        rewritten = await _rewritten(r, interactiveHead);
      }
      if (out.contains('up to date')) {
        return const GitSuccess(RebaseUpToDate());
      }
      return GitSuccess(RebaseApplied(CommitSha(await _git.head(r))));
    } finally {
      if (!kept) {
        onEnded?.call(
          RebaseEnd(
            point: point,
            rewritten: rewritten,
            unapplied: [
              for (final PlannedMessage(:commit, :text) in messages)
                if (!stage.applied(commit)) UnappliedMessage(commit, text),
            ],
            stashed: stashed,
          ),
        );
      }
      await _discard(folder);
    }
  });

  /// Only an addition puts back the raw bytes of untracked files that
  /// disappear during replay. Check the actual point, including after a stop.
  Future<bool> _savedForAddition(
    RepoLocation r,
    String? point,
    List<String> ignored,
  ) async {
    if (point == null) return false;
    final reader = WorktreeSnapshotReader(_git.runner);
    final dirs = await reader.gitDirs(r.path);
    final store = RestorePointStore(_git.runner, r.path, dirs.common);
    final state = await store.read(point);
    if (state case {
      'before': {
        'tree': {
          'files': final Map<String, dynamic> files,
          'index': final Map<String, dynamic> index,
        },
      },
    }) {
      final now = await reader.contents(r.path, ignored);
      return ignored.every((path) {
        final saved = files[path];
        return saved is String &&
            (saved.startsWith('${SavedFile.file} ') ||
                saved.startsWith('${SavedFile.executable} ')) &&
            index[path] == '' &&
            saved == now[path];
      });
    }
    return false;
  }

  /// Refuses a scripted rebase that would write over ignored files.
  Future<void> _checkReplay(
    RepoLocation r,
    String? onto,
    String head,
    List<String> commits,
    List<String> todo, {
    required String? additionPoint,
  }) async {
    var (changed: _, :ignored) = await _replay(r, onto, head, commits);
    if (ignored.isEmpty) return;
    // Git goes straight to the first commit that is not picked as it is.
    var kept = 0;
    while (kept < commits.length && todo[kept] == 'pick ${commits[kept]}') {
      kept++;
    }
    if (kept > 0 && onto != null && await isAncestor(_git, r, onto, head)) {
      ignored = (await _replay(
        r,
        commits[kept - 1],
        head,
        commits.skip(kept),
      )).ignored;
      if (ignored.isEmpty) return;
    }
    if (await _savedForAddition(r, additionPoint, ignored)) return;
    throw _Refused(_inTheWayOfRebase(ignored));
  }

  /// Refuses to go on with a rebase when one of the commits that wait adds a
  /// file where an ignored one is now.
  Future<void> _checkWaiting(RepoLocation r) async {
    final gitDir = await _gitDir(r);
    final folder = rebaseFolder(gitDir);
    if (folder == null) return;
    final commits = waitingCommits(folder);
    if (commits.isEmpty) return;
    final added = await _git.runner.runWithStdin(r.path, [
      'diff-tree',
      '--stdin',
      '-r',
      '-z',
      '--root',
      '--no-commit-id',
      '--name-only',
      '--no-renames',
      '--diff-filter=A',
    ], commits.map((commit) => '$commit\n').join());
    final ignored = await ignoredInTheWay(
      _git.runner,
      r.path,
      added.split('\x00').where((path) => path.isNotEmpty),
    );
    if (ignored.isEmpty) return;
    final notes = RebaseNotes.of(gitDir);
    if (notes?.added != null &&
        await _savedForAddition(r, notes?.point, ignored)) {
      return;
    }
    throw _Refused(
      ignoredFilesFailure(ignored, 'Move them away and go on again.'),
    );
  }

  Future<GitResult<void>> rebaseAbort(
    RepoLocation r,
    OnRebaseEnded? onEnded,
  ) => _nextStep(r, 'abort', onEnded);

  /// Runs a [step] that goes on with the operation in progress. Git reports
  /// the conflict of the next commit as a failure of the step: where the
  /// operation stops now tells the two apart.
  Future<GitResult<List<String>?>> _goOn<T>(
    RepoLocation r,
    Future<GitResult<T>> Function() step,
  ) => _guard(() async {
    final gitDir = await _gitDir(r);
    final before = await _stopAt(r, gitDir);
    switch (await step()) {
      case GitSuccess():
        return const GitSuccess(null);
      case GitFailure(:final kind, :final message, :final rawOutput):
        final now = await _stopAt(r, gitDir);
        if (now != null && now != before) {
          final unmerged = await _git.listUnmergedPaths(r);
          // Without a commit that waits, the next one could not even start.
          if (unmerged.isNotEmpty || commitWaits(gitDir)) {
            return GitSuccess(unmerged);
          }
        }
        return GitFailure(kind, message, rawOutput);
    }
  });

  /// Where the rebase, cherry-pick or revert is, or null without one: HEAD,
  /// the commit it stopped at, and its place in the list, since a list can
  /// have the same commit twice.
  Future<(String, String, String)?> _stopAt(
    RepoLocation r,
    String gitDir,
  ) async {
    String read(String name) {
      final file = File(p.join(gitDir, name));
      return file.existsSync() ? latin1.decode(file.readAsBytesSync()) : '';
    }

    final head = await _git.head(r);
    if (rebaseFolder(gitDir) case final rebase?) {
      final folder = p.basename(rebase.path);
      final place = folder == 'rebase-merge' ? 'msgnum' : 'next';
      return (head, read('REBASE_HEAD'), read('$folder/$place'));
    }
    final commit = read('CHERRY_PICK_HEAD') + read('REVERT_HEAD');
    final todo = read('sequencer/todo');
    return commit.isEmpty && todo.isEmpty ? null : (head, commit, todo);
  }

  Future<GitResult<List<String>?>> rebaseContinue(
    RepoLocation r,
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  ) => _goOn(r, () async {
    await _checkWaiting(r);
    if (await _losesFoldTarget(r)) {
      // Git skips a commit without changes on its own.
      final args = ['diff-index', '--cached', '--quiet', 'HEAD', '--'];
      if ((await _git.capture(r.path, args)).exitCode == 0) {
        throw _Refused.because(
          'This commit has no changes left, and later commits are squashed '
          'into it. Git would squash them into the commit before it. Keep one '
          'of its changes, or abort the rebase.',
        );
      }
    }
    return _nextStep(r, 'continue', onEnded, auth);
  });

  Future<GitResult<List<String>?>> rebaseSkip(
    RepoLocation r,
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  ) => _goOn(r, () async {
    await _checkWaiting(r);
    final gitDir = await _gitDir(r);
    final waiting = File(p.join(gitDir, 'REBASE_HEAD'));
    if (RebaseNotes.of(gitDir)?.added case final added?
        when waiting.existsSync() &&
            waiting.readAsStringSync().trim() == added) {
      throw _Refused.because(
        'These are the changes you are adding: without them, no commit would '
        'have them. Resolve them and continue, or abort the rebase.',
      );
    }
    if (await _losesFoldTarget(r)) {
      throw _Refused.because(
        'Later commits are squashed into this one. Without it, Git would '
        'squash them into the commit before it. Resolve it and continue, or '
        'abort the rebase.',
      );
    }
    return _nextStep(r, 'skip', onEnded, auth);
  });

  /// Whether the rebase waits for a commit that is not made yet, and folds the
  /// next one into it.
  Future<bool> _losesFoldTarget(RepoLocation r) async {
    final gitDir = await _gitDir(r);
    final folder = rebaseFolder(gitDir);
    return folder != null &&
        nextFoldsIntoCurrent(folder) &&
        // Git keeps the message here until it is committed, by whoever does.
        File(p.join(gitDir, 'MERGE_MSG')).existsSync() &&
        !File(p.join(folder.path, 'amend')).existsSync();
  }

  /// Unchanged picks can keep their ids. Count only the original commits
  /// that disappeared, including those dropped or folded into another.
  Future<int?> _rewritten(RepoLocation r, String original) async {
    if (!RegExp(r'^(?:[0-9a-f]{40}|[0-9a-f]{64})$').hasMatch(original)) {
      return null;
    }
    try {
      final result = await _git.capture(r.path, [
        'rev-list',
        '--count',
        'HEAD..$original',
        '--',
      ]);
      if (result.exitCode == 0) {
        return int.tryParse(result.stdout.toString().trim());
      }
    } on Exception {
      // The completed rebase and its restore point still stand.
    }
    return null;
  }

  /// Runs one more [step] of the rebase in progress. A rebase the app scripted
  /// goes on with its messages and settings.
  Future<GitResult<void>> _nextStep(
    RepoLocation r,
    String step,
    OnRebaseEnded? onEnded, [
    AuthSpec? auth,
  ]) => _guard(() async {
    final gitDir = await _gitDir(r);
    final notes = RebaseNotes.of(gitDir);
    final point = notes?.point;
    final interactiveHead = notes?.interactiveHead;
    final added = notes?.added;
    final unapplied = notes?.unapplied ?? const [];
    final marks = await Directory.systemTemp.createTemp('gitopen-rebase-');
    try {
      final (:config, :environment) =
          notes?.step(marks) ??
          (config: const <String>[], environment: const <String, String>{});
      final args = [...config, 'rebase', '--$step'];
      final result = await _git.capture(
        r.path,
        args,
        environment: environment,
        auth: auth,
      );
      if (rebaseFolder(gitDir) != null) {
        await _settle(r, gitDir);
      } else {
        onEnded?.call(
          RebaseEnd(
            point: point,
            rewritten:
                interactiveHead != null &&
                    step != 'abort' &&
                    result.exitCode == 0
                ? await _rewritten(r, interactiveHead)
                : null,
            unapplied: [
              for (final message in unapplied)
                if (!File(
                  p.join(marks.path, message.commit.value),
                ).existsSync())
                  message,
            ],
            putBack: added == null
                ? null
                : step == 'abort'
                ? PutBack.all
                : PutBack.bytes,
            stashed: added != null && await _isStashed(r, added),
          ),
        );
      }
      if (result.exitCode != 0) {
        throw GitProcessException(
          args,
          result.exitCode,
          result.stderr as String,
        );
      }
      return const GitSuccess(null);
    } finally {
      await _discard(marks);
    }
  });

  Future<GitResult<List<String>?>> commitEmpty(
    RepoLocation r,
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  ) => _goOn(r, () async {
    await _checkWaiting(r);
    final gitDir = await _gitDir(r);
    bool has(String name) => File(p.join(gitDir, name)).existsSync();
    final rebase = rebaseFolder(gitDir);
    final stopped = [
      if (rebase != null) 'REBASE_HEAD',
      'CHERRY_PICK_HEAD',
      'REVERT_HEAD',
    ].where(has).firstOrNull;
    if (stopped == null) {
      throw _Refused.because('No commit is waiting any more.');
    }
    const staged = ['diff-index', '--cached', '--quiet', 'HEAD', '--'];
    if ((await _git.capture(r.path, staged)).exitCode != 0) {
      throw _Refused.because('There are staged changes now. Continue instead.');
    }
    final [name, email, date, body] = (await _git.runner.run(r.path, [
      'log',
      '-1',
      '--encoding=UTF-8',
      '--date=raw',
      '--format=%an%x00%ae%x00%ad%x00%B',
      stopped,
      '--',
    ])).split('\x00');
    final marks = await Directory.systemTemp.createTemp('gitopen-rebase-');
    try {
      final message = File(p.join(marks.path, 'message'))
        ..writeAsBytesSync(
          has('MERGE_MSG')
              ? withoutConflictList(
                  File(p.join(gitDir, 'MERGE_MSG')).readAsBytesSync(),
                )
              : utf8.encode(body),
        );
      // Of a rebase the app scripted, this puts the typed message in.
      final (:config, :environment) =
          RebaseNotes.of(gitDir)?.step(marks) ??
          (config: const <String>[], environment: const <String, String>{});
      final args = [
        ...config,
        'commit',
        '--allow-empty',
        '--edit',
        '--no-status',
        '--cleanup=whitespace',
        '--file=${message.path}',
      ];
      final result = await _git.capture(
        r.path,
        args,
        environment: {
          ...environment,
          if (rebase != null) ...{
            'GIT_AUTHOR_NAME': name,
            'GIT_AUTHOR_EMAIL': email,
            'GIT_AUTHOR_DATE': date,
          },
        },
      );
      if (rebase != null) await _settle(r, gitDir);
      if (result.exitCode != 0) {
        throw GitProcessException(
          args,
          result.exitCode,
          result.stderr as String,
        );
      }
    } finally {
      await _discard(marks);
    }
    if (rebase != null) {
      // The older rebase, over patches, does not see the commit as its own.
      final patches = p.basename(rebase.path) == 'rebase-apply';
      return _nextStep(r, patches ? 'skip' : 'continue', onEnded, auth);
    }
    if (!Directory(p.join(gitDir, 'sequencer')).existsSync()) {
      return const GitSuccess(null);
    }
    return _git.runVoid(r, [
      if (stopped == 'REVERT_HEAD') 'revert' else 'cherry-pick',
      '--continue',
    ]);
  });

  /// Checks the messages noted as applied after the rebase stopped.
  Future<void> _settle(RepoLocation r, String gitDir) async {
    final notes = RebaseNotes.of(gitDir);
    if (notes == null) return;
    final head = await _git.head(r);
    notes.settle(
      head,
      await _git.runner.run(r.path, ['log', '-1', '--format=%B', head, '--']),
    );
  }

  /// Git adds a stash when it cannot put local changes back after a rebase.
  /// It is the one that starts at the commit [added], which was HEAD then.
  Future<bool> _isStashed(RepoLocation r, String added) async =>
      const LineSplitter()
          .convert(
            await _git.runner.run(r.path, ['stash', 'list', '--format=%P']),
          )
          .any((parents) => parents.startsWith(added));

  Future<String> _gitDir(RepoLocation r) async =>
      (await WorktreeSnapshotReader(_git.runner).gitDirs(r.path)).own;

  Future<void> _discard(Directory folder) async {
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Another program can hold a temporary file open.
    }
  }

  Future<GitResult<T>> _guard<T>(Future<GitResult<T>> Function() action) =>
      _git.guard(() async {
        try {
          return await action();
        } on _Refused catch (refusal) {
          return refusal.failure;
        } on FileSystemException catch (error) {
          return GitFailure(
            GitErrorKind.other,
            '${error.message}: ${error.path ?? ''}',
            '$error',
          );
        }
      });

  Future<GitResult<CherryPickOutcome>> cherryPick(
    RepoLocation r,
    CommitSha sha,
  ) => _git.guard(() async {
    // Capture stdout for conflict detection (git may write CONFLICT to
    // stdout).
    final refusal = await _refusal(r, sha.value, [
      ...['diff-tree', '--root', '--no-commit-id', sha.value],
    ], 'cherry-pick');
    if (refusal != null) return refusal;
    final result = await _git.capture(r.path, ['cherry-pick', sha.value]);
    final out = result.stdout.toString();
    final err = result.stderr.toString();
    if (result.exitCode == 0) {
      final head = await _git.head(r);
      return GitSuccess(CherryPickApplied(CommitSha(head)));
    }
    final combined = out + err;
    if (combined.contains('CONFLICT') ||
        combined.contains('after resolving the conflicts')) {
      return GitSuccess(CherryPickConflict(await _git.listUnmergedPaths(r)));
    }
    final exc = GitProcessException(
      ['cherry-pick', sha.value],
      result.exitCode,
      err,
    );
    return GitFailure(_git.classify(exc), err, err);
  });

  Future<GitResult<void>> cherryPickAbort(RepoLocation r) =>
      _git.runVoid(r, ['cherry-pick', '--abort']);

  Future<GitResult<List<String>?>> cherryPickContinue(RepoLocation r) =>
      _goOn(r, () => _git.runVoid(r, ['cherry-pick', '--continue']));

  Future<GitResult<List<String>?>> cherryPickSkip(RepoLocation r) =>
      _goOn(r, () => _git.runVoid(r, ['cherry-pick', '--skip']));

  Future<GitResult<RevertOutcome>> revert(
    RepoLocation r,
    CommitSha sha,
  ) => _git.guard(() async {
    final before = '${sha.value}^';
    final refusal = await _refusal(r, before, [
      ...['diff-tree', sha.value, before],
    ], 'revert');
    if (refusal != null) return refusal;
    final result = await _git.capture(r.path, [
      'revert',
      '--no-edit',
      sha.value,
    ]);
    final combined = '${result.stdout}\n${result.stderr}';
    if (result.exitCode == 0) {
      final head = await _git.head(r);
      return GitSuccess(RevertApplied(CommitSha(head)));
    }
    if (combined.contains('CONFLICT')) {
      final status = await _git.runner.run(
        r.path,
        [
          ...gitDiffConfig,
          'diff',
          ...gitDiffOptions,
          '--name-only',
          '--diff-filter=U',
          '-z',
        ],
      );
      return GitSuccess(
        RevertConflict(
          status.split('\x00').where((l) => l.isNotEmpty).toList(),
        ),
      );
    }
    return GitFailure(
      _git.classify(
        GitProcessException(
          ['revert'],
          result.exitCode,
          result.stderr.toString(),
        ),
      ),
      result.stderr.toString(),
      combined,
    );
  });

  Future<GitResult<void>> revertAbort(RepoLocation r) =>
      _git.runVoid(r, ['revert', '--abort']);

  Future<GitResult<List<String>?>> revertContinue(RepoLocation r) =>
      _goOn(r, () => _git.runVoid(r, ['revert', '--continue', '--no-edit']));

  Future<GitResult<List<String>?>> revertSkip(RepoLocation r) =>
      _goOn(r, () => _git.runVoid(r, ['revert', '--skip']));
}
