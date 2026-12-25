import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_dir_probe.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/commit_addition.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:path/path.dart' as p;

/// Works out previews with `git merge-tree`, which merges two commits without
/// a worktree. What it writes goes to a private object folder, deleted at the
/// end, so the repository stays as it was.
final class GitCliBranchPreviewReader
    implements BranchPreviewReader, StackPreviewReader {
  GitCliBranchPreviewReader({
    required this.runner,
    required this.reads,
    required this.probe,
    this.limit = const Duration(seconds: 20),
  });

  final GitProcessRunner runner;
  final GitReadOperations reads;
  final GitDirProbe probe;

  /// How long the search for conflicts may take.
  final Duration limit;

  /// Whether git knows `rebase.updateRefs`, once it was asked.
  bool? _movesBranches;

  @override
  Stream<BranchPreview> foresee(RepoLocation repo, PreviewRequest request) {
    final run = _Run(this, repo, request);
    return _events(run, run.go);
  }

  @override
  Stream<StackPreview> foreseeStack(
    RepoLocation repo,
    StackPlan plan, {
    StackPlan? without,
  }) {
    final run = _Run(this, repo);
    return _events(run, (tell) => run.goStack([plan, ?without], tell));
  }

  Stream<T> _events<T>(
    _Run run,
    Future<void> Function(void Function(T preview) tell) work,
  ) {
    late final StreamController<T> events;
    late final Future<void> going;
    Future<void> go() async {
      try {
        await work(events.add);
      } on _Stopped {
        // Nobody listens any more.
      } on Object catch (error, stack) {
        events.addError(GitResultRunner(runner).readError(error), stack);
      }
      unawaited(events.close());
    }

    events = StreamController(
      onListen: () => going = go(),
      onCancel: () {
        run.stop();
        return going;
      },
    );
    return events.stream;
  }

  @override
  Future<PreviewTips?> tips(RepoLocation repo, PreviewRequest request) =>
      _Run(this, repo, request).tips();
}

final class _Stopped implements Exception {
  const _Stopped();
}

final class _Run {
  _Run(this._reader, this.repo, [this.asked]);

  final GitCliBranchPreviewReader _reader;
  final RepoLocation repo;
  final PreviewRequest? asked;

  /// What is asked, unless it is the update of a stack.
  PreviewRequest get request => asked!;
  final Completer<void> _stop = Completer();
  bool _tooLong = false;

  /// Set while objects are written: where they go, and what else git reads.
  Map<String, String> _private = const {};
  late String _folder;

  void stop() {
    if (!_stop.isCompleted) _stop.complete();
  }

  Future<ProcessResult> _git(List<String> args, {String input = ''}) async {
    if (_stop.isCompleted) throw const _Stopped();
    final process = await _reader.runner.start(
      repo.path,
      args,
      environment: _private,
    );
    final ended = (
      process.stdout.transform(gitOutputDecoder).join(),
      process.stderr.transform(gitOutputDecoder).join(),
      process.exitCode,
      writeGitInput(process, utf8.encode(input)),
    ).wait;
    final done = await Future.any<Object?>([ended, _stop.future]);
    if (done == null) {
      ended.ignore();
      await _reader.runner.stop(process, repoDir: repo.path);
      throw const _Stopped();
    }
    final (out, err, exit, _) = done as (String, String, int, IOException?);
    return ProcessResult(process.pid, exit, out, err);
  }

  Future<String> _read(List<String> args, {String input = ''}) async {
    final result = await _git(args, input: input);
    if (result.exitCode != 0) {
      throw GitProcessException(args, result.exitCode, result.stderr as String);
    }
    return result.stdout as String;
  }

  /// As the action names it: see [GitResultRunner.nameOf].
  Future<String> _nameOf(String ref) async => !ref.startsWith('refs/')
      ? ref
      : (await _read(GitResultRunner.shortNameOf(ref))).trim();

  Future<PreviewTips?> tips() async {
    final result = await _git([
      'rev-parse',
      '${request.source.ref}^{commit}',
      '${request.target.ref}^{commit}',
      'HEAD^{commit}',
      '--symbolic-full-name',
      'HEAD',
    ]);
    if (result.exitCode != 0) return null;
    final [source, target, head, branch, ...] = const LineSplitter().convert(
      result.stdout as String,
    );
    return PreviewTips(
      source: CommitSha(source),
      target: CommitSha(target),
      head: CommitSha(head),
      branch: branch == 'HEAD' ? null : branch,
      staged: request.action == PreviewAction.addTo
          ? await readStaged(_reader.runner, repo.path)
          : '',
    );
  }

  Future<void> go(void Function(BranchPreview preview) tell) async {
    BranchPreview refuse(String why, [PreviewTips? tips]) => BranchPreview(
      request: request,
      tips: tips,
      refusal: why,
      conflicts: const ConflictsUnknown(''),
    );
    final PreviewRequest(:action, :source, :target) = request;
    if (whyNever(action, source, target) case final why?) {
      return tell(refuse(why));
    }
    final now = await tips();
    if (now == null) {
      final head = await _git(['rev-parse', '-q', '--verify', 'HEAD^{commit}']);
      return tell(
        refuse(
          head.exitCode == 0
              ? '${source.name} or ${target.name} is not there any more.'
              : 'The current branch has no commit yet.',
        ),
      );
    }
    if (_operation() case final operation?) {
      return tell(
        refuse('$operation is in progress: finish it or abort it first.', now),
      );
    }
    if (action == PreviewAction.addTo) {
      switch (await readAddition(_reader.runner, repo, now.target)) {
        case GitFailure(:final message):
          return tell(refuse(message, now));
        case GitSuccess(value: final addition):
          final config = await _config();
          final facts = await _add(now, addition, config);
          tell(facts);
          if (!facts.canConfirm) return;
          return tell(await _withConflicts(facts, now, config));
      }
    }
    final changed = request.changed;
    if (changed.isHead && now.branch != null) {
      return tell(refuse('A branch is checked out now.', now));
    }
    final switches = !changed.isHead && changed.ref != now.branch;
    if (switches) {
      final trees = await _reader.reads.getWorktrees(repo);
      final open = trees.where((tree) => tree.branch == changed.name);
      if (open.isNotEmpty) {
        return tell(
          refuse(
            '${changed.name} is checked out in ${open.first.path}: open that '
            'folder to change it.',
            now,
          ),
        );
      }
    }
    final config = await _config();
    final facts = await (action == PreviewAction.merge
        ? _merge(now, config, switches: switches)
        : _replay(now, config, switches: switches));
    tell(facts);
    if (!facts.canConfirm || facts.conflicts is! ConflictsPending) return;
    tell(await _withConflicts(facts, now, config));
  }

  String? _operation() => switch (inProgressOpOf(_reader.probe, repo)) {
    InProgressOp.none => null,
    InProgressOp.merge => 'A merge',
    InProgressOp.cherryPick => 'A cherry-pick',
    InProgressOp.rebase => 'A rebase',
    InProgressOp.revert => 'A revert',
    InProgressOp.bisect => 'A bisect',
  };

  static const _settings =
      r'^(user\.(name|email)|merge\.(ff|autostash)|merge\..*\.driver'
      r'|branch\..*\.mergeoptions'
      r'|rebase\.(autostash|rebasemerges|updaterefs))$';

  Future<_Config> _config() async {
    final result = await _git([
      'config',
      '-z',
      '--get-regexp',
      _settings,
    ]);
    return _Config({
      for (final entry in (result.stdout as String).split('\x00'))
        if (entry.isNotEmpty)
          if (entry.split('\n') case [final key, ...final value])
            // A key alone is a true.
            key: value.isEmpty ? 'true' : value.join('\n'),
    });
  }

  List<List<String>> _commands(List<String> action, {required bool switches}) =>
      [
        if (switches)
          [
            'switch',
            '--no-guess',
            '--no-overwrite-ignore',
            '--',
            request.changed.name,
          ],
        action,
      ];

  // ---- What changes --------------------------------------------------------

  Future<BranchPreview> _merge(
    PreviewTips now,
    _Config config, {
    required bool switches,
  }) async {
    final range = '${now.target.value}..${now.source.value}';
    final base = await _git(['merge-base', now.target.value, now.source.value]);
    final (emails, changes) = await (
      _read(['log', '--no-show-signature', '--format=%ae', range, '--']),
      _changes(ignoreSubmodules: 'dirty'),
    ).wait;
    final brought = const LineSplitter().convert(emails);
    final strategy = request.strategy;
    final behind =
        (base.stdout as String).trim() == now.target.value &&
        brought.isNotEmpty;
    // Git calls it HEAD when no branch is checked out.
    final branch = request.changed.isHead ? 'HEAD' : request.changed.name;
    final options = (config['branch.$branch.mergeoptions'] ?? '').trim();
    final words = options.split(RegExp(r'\s+'))..remove('');
    final ownOptions =
        words.every(const {'--ff', '--no-ff', '--ff-only'}.contains)
        ? null
        : options;
    // The last one counts, and any of them before merge.ff.
    final ff = words.lastOrNull ?? config.fastForward;
    final forward =
        behind &&
        ownOptions == null &&
        strategy == MergeStrategy.defaultStrategy &&
        ff != '--no-ff';
    final result = brought.isEmpty
        ? PreviewResult.upToDate
        : ownOptions != null
        ? PreviewResult.staged
        : forward
        ? PreviewResult.fastForward
        : strategy == MergeStrategy.squash
        ? PreviewResult.staged
        : PreviewResult.mergeCommit;
    final unrelated = base.exitCode != 0;
    final staged = [
      for (final c in changes)
        if (c.staged) c.path,
    ];
    final refusal = switch (result) {
      PreviewResult.upToDate => null,
      _ when ownOptions != null => null,
      _ when unrelated =>
        '${request.source.name} and ${request.target.name} share no history: '
            'Git does not merge them.',
      _
          when !behind &&
              strategy == MergeStrategy.defaultStrategy &&
              ff == '--ff-only' =>
        'Your Git settings only allow a fast-forward '
            '(${words.isEmpty ? 'merge.ff' : 'branch.$branch.mergeOptions'}), '
            'and ${request.target.name} has commits of its own.',
      _
          when !switches &&
              !behind &&
              staged.isNotEmpty &&
              !config.stashes(request.action) =>
        'Commit or unstage ${_list(staged)} first: Git does not merge over '
            'staged changes.',
      _ => null,
    };
    return BranchPreview(
      request: request,
      tips: now,
      result: result,
      refusal: refusal,
      conflicts: ownOptions != null
          ? ConflictsUnknown('They depend on branch.$branch.mergeOptions.')
          : forward && (switches || changes.isEmpty)
          ? const NoConflicts()
          : const ConflictsPending(),
      ownOptions: ownOptions,
      commits: brought.length,
      mine: brought.every(config.isMine),
      unrelated: unrelated && ownOptions == null,
      switches: switches,
      localChanges: changes.isNotEmpty,
      author: CommitSignature(
        config['user.name'] ?? '',
        config['user.email'] ?? '',
        DateTime.now(),
      ),
      commands: _commands([
        'merge',
        ...switch (strategy) {
          MergeStrategy.defaultStrategy => const [],
          MergeStrategy.noFF => const ['--no-ff'],
          MergeStrategy.squash => const ['--squash', '--ff'],
          MergeStrategy.noCommit => const ['--no-ff', '--no-commit'],
        },
        '--',
        await _nameOf(request.source.ref),
      ], switches: switches),
    );
  }

  /// A rebase or a cherry-pick: commits made again somewhere else.
  Future<BranchPreview> _replay(
    PreviewTips now,
    _Config config, {
    required bool switches,
  }) async {
    final picks = request.action == PreviewAction.cherryPick;
    final PreviewTips(source: CommitSha(value: source), :target) = now;
    final onto = target.value;
    final commands = _commands(
      picks
          ? ['cherry-pick', source]
          : ['rebase', '--', await _nameOf(request.target.ref)],
      switches: switches,
    );
    final (base, log, changes, ahead) = await (
      _git(['merge-base', onto, source]),
      _read(
        picks
            ? [..._log, '--max-count=1', source, '--']
            : [
                ..._log,
                '--reverse',
                '--topo-order',
                '--right-only',
                '--cherry-mark',
                '$onto...$source',
                '--',
              ],
      ),
      _changes(ignoreSubmodules: picks ? 'dirty' : 'all'),
      _read(['rev-list', '--count', '$source..$onto', '--']),
    ).wait;
    final all = _parse(log);
    final merges = all.where((c) => c.info.parentShas.length > 1).length;
    final replayed = [
      for (final c in all)
        if (picks || (c.info.parentShas.length < 2 && !c.isThere)) c.info,
    ];
    final based = (base.stdout as String).trim();
    final commits = int.parse(ahead.trim());
    final tracked = [
      for (final c in changes)
        if (c.tracked) c.path,
    ];
    final staged = [
      for (final c in changes)
        if (c.staged) c.path,
    ];

    final PreviewResult result;
    if (picks) {
      result = based == source ? PreviewResult.upToDate : PreviewResult.picked;
    } else if (based == onto && (merges == 0 || config.keepsMerges)) {
      result = PreviewResult.upToDate;
    } else if (all.isEmpty) {
      result = PreviewResult.fastForward;
    } else {
      result = PreviewResult.rewritten;
    }
    final String? refusal;
    if (result == PreviewResult.upToDate) {
      refusal = null;
    } else if (picks && merges > 0) {
      refusal =
          '${request.source.name} is a merge: Git cannot tell which side to '
          'copy.';
    } else if (switches) {
      refusal = null;
    } else if (picks) {
      refusal = staged.isEmpty
          ? null
          : 'Commit or unstage ${_list(staged)} first: Git does not copy a '
                'commit over staged changes.';
    } else {
      refusal = tracked.isEmpty || config.stashes(request.action)
          ? null
          : 'Commit or stash ${_list(tracked)} first: a rebase needs a folder '
                'without changes.';
    }

    var published = const <CommitSha>{};
    if (result == PreviewResult.rewritten) {
      final local = await _read([
        'rev-list',
        '$onto..$source',
        '--not',
        '--remotes',
      ]);
      published =
          {
            for (final commit in replayed) commit.sha,
          }.difference({
            for (final sha in const LineSplitter().convert(local))
              CommitSha(sha),
          });
    }
    final moving =
        result == PreviewResult.rewritten &&
            config.updatesRefs &&
            await _movesBranches()
        ? await _takenAlong(now, {
            for (final c in all)
              if (!c.isThere &&
                  (config.keepsMerges || c.info.parentShas.length < 2))
                c.info.sha.value,
          })
        : const <String>[];
    return BranchPreview(
      request: request,
      tips: now,
      result: result,
      refusal: refusal,
      conflicts: result == PreviewResult.fastForward && changes.isEmpty
          ? const NoConflicts()
          : config.keepsMerges && merges > 0 && !picks
          ? const ConflictsUnknown(
              'Your Git settings make the merges again (rebase.rebaseMerges).',
            )
          : const ConflictsPending(),
      replayed: replayed,
      commits: commits,
      mine: all.every((c) => config.isMine(c.info.author.email)),
      published: published,
      dropped: picks ? 0 : all.where((c) => c.isThere).length,
      merges: config.keepsMerges ? 0 : merges,
      unrelated: base.exitCode != 0,
      switches: switches,
      localChanges: changes.isNotEmpty,
      commands: commands,
      moving: moving,
    );
  }

  /// Whether git is 2.38 or later, which brought `rebase.updateRefs`.
  Future<bool> _movesBranches() async {
    if (_reader._movesBranches case final known?) return known;
    final version = RegExp(
      r'(\d+)\.(\d+)',
    ).firstMatch(await _read(['version']));
    if (version == null) return true;
    final major = int.parse(version[1]!);
    return _reader._movesBranches =
        major > 2 || major == 2 && int.parse(version[2]!) >= 38;
  }

  /// The local branches on one of [commits], which git moves when it makes
  /// those again, but for the ones another folder needs where they are.
  Future<List<String>> _takenAlong(PreviewTips now, Set<String> commits) async {
    final heads = await _read([
      'for-each-ref',
      '--format=%(objectname) %(refname) %(symref) %(worktreepath)',
      'refs/heads',
    ]);
    final worktrees = WorktreeSnapshotReader(_reader.runner);
    final names = <String>[];
    for (final line in const LineSplitter().convert(heads)) {
      // An alias goes where its branch goes.
      if (line.split(' ') case [
        final sha,
        final ref,
        '',
        final folder,
        ...,
      ] when commits.contains(sha) && ref != request.changed.ref) {
        final name = ref.substring('refs/heads/'.length);
        // This folder leaves its branch to rebase the other one.
        if (ref == now.branch ||
            folder.isEmpty && await worktrees.gitUse(repo.path, name) == null) {
          names.add(name);
        }
      }
    }
    return names;
  }

  /// What is staged, folded into a commit, and the commits after it.
  Future<BranchPreview> _add(
    PreviewTips now,
    Addition addition,
    _Config config,
  ) async {
    final target = addition.target.short();
    final onto = addition.onto;
    final (log, heads, changes) = await (
      _read([
        ..._log,
        '--reverse',
        '--topo-order',
        if (onto != null) '^${onto.value}',
        now.head.value,
        '--',
      ]),
      _read([
        'for-each-ref',
        '--format=%(objectname) %(refname)',
        '--contains=${now.target.value}',
        'refs/heads',
      ]),
      _changes(ignoreSubmodules: 'dirty'),
    ).wait;
    final commits = [for (final commit in _parse(log)) commit.info];
    final made = {for (final commit in commits) commit.sha.value};
    final written = {
      ...addition.paths,
      for (final change in changes)
        if (change.staged) change.path,
    };
    final inTheWay = [
      for (final (:path, :staged, :tracked) in changes)
        if (!staged && !tracked)
          if (written.contains(path) ||
              path.endsWith('/') && written.any(path.isPrefixOf))
            path,
    ];
    return BranchPreview(
      request: request,
      tips: now,
      result: PreviewResult.rewritten,
      refusal: inTheWay.isEmpty
          ? null
          : 'A commit to make again has ${_list(inTheWay)}, which '
                '${inTheWay.length == 1 ? 'is a file' : 'are files'} of yours '
                'that Git does not know: move or take '
                '${inTheWay.length == 1 ? 'it' : 'them'} first.',
      replayed: commits,
      mine: commits.every((c) => config.isMine(c.author.email)),
      localChanges: changes.isNotEmpty,
      commands: [
        ['commit', '--fixup=$target'],
        [
          'rebase',
          '--interactive',
          '--autosquash',
          '--autostash',
          if (onto == null) '--root' else '$target^',
        ],
      ],
      staying: [
        for (final line in const LineSplitter().convert(heads))
          if (line.split(' ') case [
            final sha,
            final ref,
          ] when ref != now.branch && made.contains(sha))
            ref.substring('refs/heads/'.length),
      ],
    );
  }

  static const _log = [
    'log',
    '-z',
    '--no-show-signature',
    '--format=%H%x00%P%x00%an%x00%ae%x00%aI%x00%cn%x00%ce%x00%cI%x00%s%x00%m',
  ];

  static List<({CommitInfo info, bool isThere})> _parse(String log) {
    // Each record ends with its own NUL after the one of the last field.
    final f = log.split('\x00');
    return [
      for (var i = 0; i + 9 < f.length; i += 10)
        (
          info: CommitInfo(
            sha: CommitSha(f[i]),
            parentShas: [
              for (final sha in f[i + 1].split(' '))
                if (sha.isNotEmpty) CommitSha(sha),
            ],
            author: CommitSignature(
              f[i + 2],
              f[i + 3],
              DateTime.parse(f[i + 4]),
            ),
            committer: CommitSignature(
              f[i + 5],
              f[i + 6],
              DateTime.parse(f[i + 7]),
            ),
            summary: f[i + 8],
            message: f[i + 8],
          ),
          isThere: f[i + 9] == '=',
        ),
    ];
  }

  /// The uncommitted changes, with new files.
  Future<List<({String path, bool staged, bool tracked})>> _changes({
    required String ignoreSubmodules,
  }) async {
    final out = await _read([
      '--no-optional-locks',
      'status',
      '--porcelain',
      '-z',
      '--no-renames',
      '--untracked-files=normal',
      '--ignore-submodules=$ignoreSubmodules',
    ]);
    return [
      for (final entry in out.split('\x00'))
        if (entry.length > 3)
          (
            path: entry.substring(3),
            staged: entry[0] != ' ' && entry[0] != '?',
            tracked: entry[0] != '?',
          ),
    ];
  }

  static String _list(List<String> paths) => paths.length > 2
      ? '${paths.first} and ${paths.length - 1} more files'
      : paths.join(' and ');

  // ---- A stack -------------------------------------------------------------

  /// The first of [plans], and the other one next to it.
  Future<void> goStack(
    List<StackPlan> plans,
    void Function(StackPreview preview) tell,
  ) async {
    final found = [
      for (final plan in plans)
        StackPreview(plan, [
          if (plan.canStart)
            for (final step in plan.steps) await _stackStep(step),
        ]),
    ];
    void show() => tell(
      StackPreview(
        found.first.plan,
        found.first.steps,
        found.elementAtOrNull(1),
      ),
    );
    show();
    if (!plans.any((plan) => plan.canStart)) return;
    final config = await _config();
    for (final (i, StackPreview(:plan, steps: facts)) in [...found].indexed) {
      if (!plan.canStart) continue;
      found[i] = StackPreview(
        plan,
        await _apart(
          () => _replayStack(facts, config),
          (why) => [
            for (final step in facts) step.found(ConflictsUnknown(why)),
          ],
        ),
      );
      show();
    }
  }

  Future<StackStepPreview> _stackStep(StackStep step) async {
    final kept = step.kept;
    final range = '${step.base}..${step.tip}';
    final (keptLog, keptLocal, log, local) = await (
      kept.isEmpty
          ? Future.value('')
          : _read([..._log, '--no-walk=unsorted', ...kept, '--']),
      kept.isEmpty
          ? Future.value('')
          : _read([
              'rev-list',
              ...kept,
              '--not',
              PreviewEnd.local(step.parent).ref,
              '--remotes',
              '--',
            ]),
      _read([..._log, '--reverse', '--topo-order', range, '--']),
      _read(['rev-list', '--count', range, '--not', '--remotes']),
    ).wait;
    final own = _parse(log).length;
    return StackStepPreview(
      step,
      commits: [for (final c in _parse('$keptLog$log')) c.info],
      published:
          kept.where((sha) => !keptLocal.contains(sha)).length +
          own -
          int.parse(local.trim()),
    );
  }

  /// Every branch on what its parent becomes.
  Future<List<StackStepPreview>> _replayStack(
    List<StackStepPreview> steps,
    _Config config,
  ) async {
    final become = <String, String>{};
    final stopped = <String>{};
    final found = <StackStepPreview>[];
    for (final preview in steps) {
      final StackStep(:branch, :parent, :tip) = preview.step;
      if (stopped.contains(parent)) {
        stopped.add(branch);
        found.add(
          preview.found(
            ConflictsUnknown('Not known until "$parent" is solved.'),
          ),
        );
        continue;
      }
      final under = PreviewEnd.local(parent).ref;
      await _findOwnMerges(under, tip, config);
      final commits = preview.commits;
      final made = await _remake(become[parent] ?? under, commits, config);
      if (made.conflicts.isNotEmpty) stopped.add(branch);
      become[branch] = made.tree;
      found.add(
        preview.found(
          made.conflicts.isEmpty
              ? const NoConflicts()
              : ConflictsExpected(
                  made.conflicts,
                  at: commits[made.done],
                  later: commits.length - made.done - 1,
                ),
          commits: [...made.kept, ...commits.skip(made.done)],
        ),
      );
    }
    return found;
  }

  // ---- Conflicts -----------------------------------------------------------

  Future<BranchPreview> _withConflicts(
    BranchPreview facts,
    PreviewTips now,
    _Config config,
  ) => _apart(() async {
    await _findOwnMerges(now.target.value, now.source.value, config);
    final (preview, tree) = await switch (facts.result!) {
      _ when request.action == PreviewAction.addTo => _foldIn(
        facts,
        now,
        config,
      ),
      PreviewResult.fastForward => Future.value((
        facts.copyWith(conflicts: const NoConflicts()),
        request.action == PreviewAction.merge
            ? now.source.value
            : now.target.value,
      )),
      PreviewResult.rewritten ||
      PreviewResult.picked => _replayAll(facts, now, config),
      _ => _mergeOnce(facts, now, config),
    };
    return config.stashes(request.action)
        ? preview
        : await _overChanges(preview, now, tree);
  }, (why) => facts.copyWith(conflicts: ConflictsUnknown(why)));

  /// Runs [look] with a private object folder and little time, or says why
  /// that did not work.
  Future<T> _apart<T>(
    Future<T> Function() look,
    T Function(String why) unknown,
  ) async {
    final timer = Timer(_reader.limit, () {
      _tooLong = true;
      stop();
    });
    final folder = Directory.systemTemp.createTempSync('gitopen-preview-');
    try {
      await _open(folder);
      return await look();
    } on _Stopped {
      if (!_tooLong) rethrow;
      return unknown('It takes too long here.');
    } on _OwnMergeProgram catch (error) {
      return unknown(
        'This repository merges ${error.path} with a program of its own.',
      );
    } on GitProcessException catch (error) {
      appLog.w('preview: $error');
      return unknown(
        // A usage error: the option came with 2.38.
        error.exitCode == 129
            ? 'This needs Git 2.38 or later.'
            : 'Git could not tell.',
      );
    } finally {
      timer.cancel();
      _private = const {};
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (error) {
        appLog.w('preview: ${folder.path} is left: ${error.message}');
      }
    }
  }

  /// From here on git writes its objects in [folder] and nowhere else.
  Future<void> _open(Directory folder) async {
    final [objects, gitDir] = const LineSplitter().convert(
      await _read([
        'rev-parse',
        '--path-format=absolute',
        '--git-path',
        'objects',
        '--git-dir',
      ]),
    );
    final own = Directory(p.join(folder.path, 'objects'))..createSync();
    _folder = p.join(folder.path, 'work');
    Directory(_folder).createSync();
    final separator = Platform.isWindows ? ';' : ':';
    _private = {
      'GIT_OBJECT_DIRECTORY': own.path,
      'GIT_ALTERNATE_OBJECT_DIRECTORIES':
          objects.contains(separator) || objects.startsWith('"')
          ? '"${objects.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"'
          : objects,
      'GIT_DIR': gitDir,
      // A missing object of a partial clone would come from the network.
      'GIT_NO_LAZY_FETCH': '1',
      'GIT_AUTHOR_NAME': 'preview',
      'GIT_AUTHOR_EMAIL': 'preview',
      'GIT_COMMITTER_NAME': 'preview',
      'GIT_COMMITTER_EMAIL': 'preview',
    };
  }

  /// Stops when both lines changed a file that the repository merges with a
  /// program of its own: it could write anywhere, so it does not run here.
  Future<void> _findOwnMerges(
    String ours,
    String theirs,
    _Config config,
  ) async {
    if (config.drivers.isEmpty) return;
    final sides = <Set<String>>[];
    for (final range in [
      '$ours...$theirs',
      if (asked?.action == PreviewAction.addTo)
        '--cached'
      else
        '$theirs...$ours',
    ]) {
      final args = ['diff', '--name-only', '--no-ext-diff', '-z', range, '--'];
      final changed = await _git(args);
      // Lines without a common commit have no file in common either.
      if (changed.exitCode != 0) return;
      sides.add((changed.stdout as String).split('\x00').toSet()..remove(''));
    }
    final both = sides.first.intersection(sides.last);
    if (both.isEmpty) return;
    final attributes = (await _read([
      'check-attr',
      '-z',
      '--stdin',
      'merge',
    ], input: '${both.join('\x00')}\x00')).split('\x00');
    for (var i = 2; i < attributes.length; i += 3) {
      if (config.drivers.contains(attributes[i])) {
        throw _OwnMergeProgram(attributes[i - 2]);
      }
    }
  }

  /// Merges two commits in memory.
  Future<({String tree, List<String> conflicts})> _mergeTree(
    String ours,
    String theirs,
    _Config config,
  ) async {
    final drivers = config.drivers;
    final args = [
      // Never the program itself, and what git prepares for it goes here.
      if (drivers.isNotEmpty) ...['-C', _folder],
      for (final name in drivers) ...['-c', 'merge.$name.driver=false'],
      'merge-tree',
      '--write-tree',
      '--name-only',
      '-z',
      '--no-messages',
      '--allow-unrelated-histories',
      ours,
      theirs,
    ];
    final result = await _git(args);
    if (result.exitCode != 0 && result.exitCode != 1) {
      throw GitProcessException(args, result.exitCode, result.stderr as String);
    }
    final [tree, ...paths] = (result.stdout as String).split('\x00');
    final conflicts = {
      if (result.exitCode == 1)
        for (final path in paths)
          if (path.isNotEmpty) path,
    }.toList();
    return (tree: tree, conflicts: conflicts);
  }

  Future<(BranchPreview, String)> _mergeOnce(
    BranchPreview facts,
    PreviewTips now,
    _Config config,
  ) async {
    final merged = await _mergeTree(now.target.value, now.source.value, config);
    final found = merged.conflicts.isEmpty
        ? const NoConflicts()
        : ConflictsExpected(merged.conflicts);
    return (facts.copyWith(conflicts: found), merged.tree);
  }

  /// Folds what is staged into the target, then makes the commits after it
  /// again.
  Future<(BranchPreview, String?)> _foldIn(
    BranchPreview facts,
    PreviewTips now,
    _Config config,
  ) async {
    final [first, ...later] = facts.replayed;
    final head = now.head.value;
    final target = now.target.value;
    // Git writes in the index it makes a tree of.
    final index = File(p.join(_private['GIT_DIR']!, 'index'));
    final own = index.copySync(p.join(_folder, 'index'));
    final objects = _private;
    _private = {...objects, 'GIT_INDEX_FILE': own.path};
    final staged = (await _read(['write-tree'])).trim();
    _private = objects;

    Future<String> make(String tree, String parent) async => (await _read([
      'commit-tree',
      tree,
      '-p',
      parent,
      '-m',
      'preview',
    ])).trim();
    final folded = await _mergeTree(
      await make('$target^{tree}', head),
      await make(staged, head),
      config,
    );
    if (folded.conflicts.isNotEmpty) {
      return (
        facts.copyWith(
          conflicts: ConflictsExpected(
            folded.conflicts,
            at: first,
            later: later.length,
          ),
        ),
        null,
      );
    }
    if (first.parentShas.firstOrNull case final parent?) {
      final [before, old] = const LineSplitter().convert(
        await _read(['rev-parse', '${parent.value}^{tree}', '$target^{tree}']),
      );
      if (folded.tree == before && old != before) {
        return (facts.copyWith(refusal: additionEmpties(first.sha)), null);
      }
    }
    final (preview, tree) = await _replayAll(
      facts.copyWith(replayed: later),
      PreviewTips(
        source: now.source,
        target: CommitSha(await make(folded.tree, target)),
        head: now.head,
      ),
      config,
    );
    return (
      preview.copyWith(
        replayed: [first, ...preview.replayed],
        refusal: preview.conflicts is NoConflicts && tree != staged
            ? additionLost(first.sha)
            : null,
      ),
      null,
    );
  }

  Future<(BranchPreview, String?)> _replayAll(
    BranchPreview facts,
    PreviewTips now,
    _Config config,
  ) async {
    final commits = facts.replayed;
    final made = await _remake(now.target.value, commits, config);
    final (:kept, :done, :conflicts, :tree) = made;
    if (conflicts.isNotEmpty) {
      return (
        facts.copyWith(
          replayed: [...kept, ...commits.skip(done)],
          dropped: facts.dropped + done - kept.length,
          conflicts: ConflictsExpected(
            conflicts,
            at: commits[done],
            later: commits.length - done - 1,
          ),
        ),
        tree,
      );
    }
    if (request.action == PreviewAction.cherryPick && kept.isEmpty) {
      return (
        facts.copyWith(
          result: PreviewResult.upToDate,
          conflicts: const NoConflicts(),
        ),
        null,
      );
    }
    return (
      facts.copyWith(
        replayed: kept,
        dropped: facts.dropped + commits.length - kept.length,
        conflicts: const NoConflicts(),
      ),
      tree,
    );
  }

  /// Makes each commit again on the one before, as a rebase does: the change
  /// from its parent, merged into the tree reached so far, [onto] first. It
  /// stops at the first commit with conflicts, after `done` of them.
  Future<
    ({List<CommitInfo> kept, int done, List<String> conflicts, String tree})
  >
  _remake(String onto, List<CommitInfo> commits, _Config config) async {
    final empty = commits.every((commit) => commit.parentShas.isNotEmpty)
        ? ''
        : (await _read(['mktree'])).trim();
    final trees = const LineSplitter().convert(
      await _read(
        ['cat-file', '--batch-check=%(objectname)'],
        input: [
          '$onto^{tree}',
          for (final commit in commits) ...[
            '${commit.sha.value}^{tree}',
            if (commit.parentShas.firstOrNull case final parent?)
              '${parent.value}^{tree}'
            else
              empty,
          ],
        ].join('\n'),
      ),
    );
    var tree = trees.first;
    final kept = <CommitInfo>[];
    for (final (i, commit) in commits.indexed) {
      final own = trees[1 + i * 2];
      final parent = trees[2 + i * 2];
      final before = tree;
      if (parent == tree) {
        tree = own;
      } else {
        final base = (await _read([
          'commit-tree',
          tree,
          for (final sha in commit.parentShas.take(1)) ...['-p', sha.value],
          '-m',
          'preview',
        ])).trim();
        final made = await _mergeTree(base, commit.sha.value, config);
        tree = made.tree;
        if (made.conflicts.isNotEmpty) {
          return (kept: kept, done: i, conflicts: made.conflicts, tree: tree);
        }
      }
      // A commit that has become empty is left out; one that always was stays.
      if (tree != before || own == parent) kept.add(commit);
    }
    return (
      kept: kept,
      done: commits.length,
      conflicts: const <String>[],
      tree: tree,
    );
  }

  /// Git stops before it writes over uncommitted changes. They are settled
  /// with the person before a switch.
  Future<BranchPreview> _overChanges(
    BranchPreview preview,
    PreviewTips now,
    String? tree,
  ) async {
    if (tree == null || preview.switches || !preview.localChanges) {
      return preview;
    }
    final written = (await _read([
      'diff-tree',
      '-r',
      '-z',
      '--name-only',
      '--no-renames',
      now.head.value,
      tree,
    ])).split('\x00').toSet()..remove('');
    _private = const {};
    final inTheWay = [
      for (final change in await _changes(ignoreSubmodules: 'dirty'))
        // A new folder stands for its files.
        if (written.contains(change.path) ||
            change.path.endsWith('/') && written.any(change.path.isPrefixOf))
          change.path,
    ];
    if (inTheWay.isEmpty) return preview;
    return preview.copyWith(
      refusal:
          'Your changes to ${_list(inTheWay)} are in the way: commit or stash '
          'them first.',
    );
  }
}

extension on String {
  bool isPrefixOf(String other) => other.startsWith(this);
}

final class _OwnMergeProgram implements Exception {
  const _OwnMergeProgram(this.path);
  final String path;
}

/// The settings of git that change what a merge or a rebase does.
final class _Config {
  _Config(this._values);
  final Map<String, String> _values;

  String? operator [](String key) => _values[key];

  /// Git puts uncommitted changes aside on its own for [action].
  bool stashes(PreviewAction action) =>
      action != PreviewAction.cherryPick &&
      const {'true', 'yes', 'on', '1'}.contains(
        _values['${action.name}.autostash']?.toLowerCase(),
      );

  static const _off = {null, '', 'false', 'no', 'off', '0'};

  bool get keepsMerges =>
      !_off.contains(_values['rebase.rebasemerges']?.toLowerCase());

  /// A rebase takes along the branches on the commits it makes again.
  bool get updatesRefs =>
      !_off.contains(_values['rebase.updaterefs']?.toLowerCase());

  /// `merge.ff`, as the option that says the same.
  String get fastForward => switch (_values['merge.ff']) {
    'only' => '--ff-only',
    final ff? when _off.contains(ff.toLowerCase()) => '--no-ff',
    _ => '--ff',
  };

  bool isMine(String email) =>
      email.toLowerCase() == _values['user.email']?.toLowerCase();

  /// Names of the merge programs the repository can ask for.
  late final List<String> drivers = [
    for (final key in _values.keys)
      if (key.startsWith('merge.') && key.endsWith('.driver'))
        key.substring('merge.'.length, key.length - '.driver'.length),
  ];
}
