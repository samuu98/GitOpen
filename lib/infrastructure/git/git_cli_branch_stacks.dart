import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_dir_probe.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/commit_addition.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:gitopen/infrastructure/git/restore_point_store.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

const _heads = 'refs/heads/';

/// A commit, and what a copy of it keeps.
typedef _Commit = ({
  String sha,
  (String name, String email, String date) author,
  String subject,
  bool merge,
});

/// Keeps the parents in `branch.<name>.gitopen-parent`, and moves the branches
/// with one `git rebase --onto` each. An update that stops leaves its place in
/// [stackStateFile], so it goes on after a restart of the app.
final class GitCliBranchStacks implements BranchStackOperations {
  GitCliBranchStacks({
    GitProcessRunner? runner,
    this.probe = const IoGitDirProbe(),
  }) : _git = GitResultRunner(runner ?? GitProcessRunner());

  final GitResultRunner _git;
  final GitDirProbe probe;

  GitProcessRunner get _runner => _git.runner;
  late final _worktrees = WorktreeSnapshotReader(_runner);

  // ---- Parents -------------------------------------------------------------

  @override
  Future<Map<String, RecordedParent>> recordedParents(RepoLocation repo) async {
    const args = [
      'config',
      '--local',
      '-z',
      '--get-regexp',
      r'^branch\..*\.gitopen-(parent|base)$',
    ];
    final result = await _runner.capture(repo.path, args);
    // Exit 1: no such setting.
    if (result.exitCode > 1) {
      throw GitProcessException(
        args,
        result.exitCode,
        result.stderr as String,
      );
    }
    final names = <String, String>{};
    final bases = <String, String>{};
    for (final record in (result.stdout as String).split('\x00')) {
      final end = record.indexOf('\n');
      if (end < 0) continue;
      final key = record.substring(0, end);
      final dot = key.lastIndexOf('.');
      if (dot <= 'branch.'.length) continue;
      final into = key.endsWith('.gitopen-parent') ? names : bases;
      into[key.substring('branch.'.length, dot)] = record.substring(end + 1);
    }
    return {
      for (final MapEntry(key: branch, value: parent) in names.entries)
        branch: RecordedParent(parent, base: bases[branch]),
    };
  }

  @override
  Future<Map<String, int?>> behind(
    RepoLocation repo,
    BranchParents parents,
    Map<String, CommitSha> tips,
  ) async {
    final wanted = <String, Set<String>>{};
    for (final child in parents.children) {
      if (tips[parents[child]!.name] case final tip?) {
        wanted.putIfAbsent(tip.value, () => {}).add(child);
      }
    }
    final behind = <String, int?>{};
    final all = wanted.keys.toList();
    // A few parents at a time: git compares every branch with each of them.
    for (var i = 0; i < all.length; i += 20) {
      final shas = all.skip(i).take(20).toList();
      final children = {for (final sha in shas) ...wanted[sha]!};
      final result = await _runner.capture(repo.path, [
        'for-each-ref',
        '--format=%(refname)${shas.map(_missingFrom).join()}',
        // More names could be too long for a command line.
        if (children.length > 50) _heads else ...children.map(_ref),
      ]);
      if (result.exitCode != 0) {
        // Git before 2.41 does not count, but it knows who has a commit.
        for (final sha in shas) {
          final up = const LineSplitter()
              .convert(
                await _runner.run(repo.path, [
                  'for-each-ref',
                  '--format=%(refname)',
                  '--contains=$sha',
                  _heads,
                ]),
              )
              .toSet();
          for (final child in wanted[sha]!) {
            if (!up.contains(_ref(child))) behind[child] = null;
          }
        }
        continue;
      }
      for (final line in const LineSplitter().convert(
        result.stdout as String,
      )) {
        final [ref, ...counts] = line.split('\x00');
        final child = ref.substring(_heads.length);
        for (final (i, sha) in shas.indexed) {
          if (!wanted[sha]!.contains(child)) continue;
          final missing = int.parse(counts[i].split(' ').last);
          if (missing > 0) behind[child] = missing;
        }
      }
    }
    return behind;
  }

  static String _missingFrom(String sha) => '%00%(ahead-behind:$sha)';

  static String _ref(String branch) => '$_heads$branch';

  Future<Map<String, String>> _tips(RepoLocation repo) async => {
    for (final line in const LineSplitter().convert(
      await _runner.run(repo.path, [
        'for-each-ref',
        '--format=%(objectname) %(refname)',
        _heads,
      ]),
    ))
      line.substring(line.indexOf(' ') + 1 + _heads.length): line.substring(
        0,
        line.indexOf(' '),
      ),
  };

  @override
  Future<GitResult<void>> setParent(
    RepoLocation repo,
    String branch,
    String? parent,
  ) => _git.guard(() async {
    if (parent == null) return reparent(repo, {branch: null});
    final (tips, recorded) = await (_tips(repo), recordedParents(repo)).wait;
    for (final name in [branch, parent]) {
      if (!tips.containsKey(name)) return _refuse('"$name" is not there.');
    }
    if (branch == parent) return _refuse('A branch cannot stand on itself.');
    final parents = BranchParents(recorded, branches: tips.keys.toSet());
    if (parents.standsOn(parent, branch)) {
      return _refuse(
        '"$parent" stands on "$branch", so "$branch" cannot stand on it.',
      );
    }
    final base = await _baseOf(repo, branch, parent);
    return reparent(repo, {branch: RecordedParent(parent, base: base)});
  });

  static GitFailure<T> _refuse<T>(String message) =>
      GitFailure(GitErrorKind.other, message);

  @override
  Future<GitResult<void>> reparent(
    RepoLocation repo,
    Map<String, RecordedParent?> parents,
  ) => _git.guard(() async {
    for (final MapEntry(key: branch, value: parent) in parents.entries) {
      await _set(repo, branch, 'parent', parent?.name);
      await _set(repo, branch, 'base', parent?.base);
    }
    return const GitSuccess(null);
  });

  Future<void> _set(
    RepoLocation repo,
    String branch,
    String key,
    String? value,
  ) async {
    final name = 'branch.$branch.gitopen-$key';
    final args = value == null
        ? ['config', '--local', '--unset-all', name]
        : ['config', '--local', '--replace-all', name, value];
    final result = await _runner.capture(repo.path, args);
    // Exit 5: there was nothing to remove.
    if (result.exitCode == 0 || value == null && result.exitCode == 5) return;
    throw GitProcessException(args, result.exitCode, result.stderr as String);
  }

  @override
  Future<GitResult<void>> renamed(
    RepoLocation repo,
    String oldName,
    String newName,
  ) => _git.guard(
    () async => reparent(repo, {
      for (final MapEntry(key: child, value: parent) in (await recordedParents(
        repo,
      )).entries)
        if (parent.name == oldName)
          child: RecordedParent(newName, base: parent.base),
    }),
  );

  @override
  Future<Map<String, RecordedParent?>> parentsWithout(
    RepoLocation repo,
    String name,
  ) async {
    final recorded = await recordedParents(repo);
    if (!recorded.values.any((parent) => parent.name == name)) return const {};
    final tips = await _tips(repo);
    final parents = BranchParents(recorded, branches: tips.keys.toSet());
    final children = parents.childrenOf(name);
    final below = parents[name];
    if (below == null) return {for (final child in children) child: null};
    final own = await _baseOf(repo, name, below.name, recorded: below.base);
    final merged =
        own != null &&
        (own == tips[name] ||
            await _isIn(repo, own, tips[name]!, tips[below.name]!));
    return {
      for (final child in children)
        child: RecordedParent(
          below.name,
          // The commits of a branch that was not merged stay with its child.
          base: merged
              ? await _baseOf(repo, child, name, recorded: parents[child]!.base)
              : await _baseOf(repo, child, below.name),
        ),
    };
  }

  /// Where the own commits of [branch] begin when it stands on [parent]: the
  /// last commit of it that is, or was, the parent. Null when the two share no
  /// history.
  Future<String?> _baseOf(
    RepoLocation repo,
    String branch,
    String parent, {
    String? recorded,
  }) async {
    final forked = await _git.capture(repo.path, [
      'merge-base',
      _ref(parent),
      _ref(branch),
    ]);
    final fork = forked.exitCode == 0 ? (forked.stdout as String).trim() : null;
    final own = const LineSplitter().convert(
      await _runner.run(repo.path, [
        'rev-list',
        '--topo-order',
        _ref(branch),
        if (fork != null) '^$fork',
        '--',
      ]),
    );
    if (own.isEmpty) return fork;
    final (was, had) = await (
      _history(repo, parent),
      _history(repo, branch),
    ).wait;
    // The parent can have been at a commit made here, when the branch was
    // merged into it and that was undone.
    final made = {
      for (final (:sha, :how) in had)
        if (_makes.hasMatch(how)) sha,
    };
    final parentWas = {for (final entry in was) entry.sha}.difference(made);
    for (final sha in own) {
      if (sha == recorded || parentWas.contains(sha)) return sha;
    }
    return fork;
  }

  static final _makes = RegExp('^(commit|rebase|cherry-pick|revert|am)');

  /// The commits [branch] has been at, and how it got there.
  Future<List<({String sha, String how})>> _history(
    RepoLocation repo,
    String branch,
  ) async {
    final result = await _git.capture(repo.path, [
      'log',
      '--walk-reflogs',
      '--no-show-signature',
      '--format=%H %gs',
      _ref(branch),
      '--',
    ]);
    return [
      for (final line in const LineSplitter().convert(result.stdout as String))
        if (line.split(' ') case [final sha, ...final how])
          (sha: sha, how: how.join(' ')),
    ];
  }

  /// The commits [revisions] name, the oldest first.
  Future<List<_Commit>> _commits(
    RepoLocation repo,
    List<String> revisions,
  ) async => [
    for (final line in const LineSplitter().convert(
      await _runner.runWithStdin(repo.path, [
        'log',
        '--stdin',
        '--reverse',
        '--topo-order',
        '--no-show-signature',
        '--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%s',
      ], revisions.map((revision) => '$revision\n').join()),
    ))
      if (line.split('\x00') case [
        final sha,
        final parents,
        final name,
        final email,
        final date,
        ...final subject,
      ])
        (
          sha: sha,
          author: (name, email, date),
          subject: subject.join(' '),
          merge: parents.contains(' '),
        ),
  ];

  /// The commits of [base] that would be on no branch once those in [moving]
  /// have moved, and that [parent] has in no other form. The oldest first.
  Future<List<DroppedCommit>> _dropped(
    RepoLocation repo,
    String base,
    String parent,
    Set<String> moving,
  ) async {
    final refs = await _runner.run(repo.path, [
      'for-each-ref',
      '--format=%(objectname) %(refname)',
      _heads,
      'refs/remotes/',
    ]);
    bool moves(String ref) => moving.any(
      // What a branch was pushed to moves with it.
      (name) =>
          ref.startsWith(_heads) ? ref == _ref(name) : ref.endsWith('/$name'),
    );
    final gone = await _commits(repo, [
      base,
      '^$parent',
      for (final line in const LineSplitter().convert(refs))
        if (line.split(' ') case [final sha, final ref] when !moves(ref))
          '^$sha',
    ]);
    if (gone.isEmpty) return const [];
    final forked = await _git.capture(repo.path, ['merge-base', parent, base]);
    if (forked.exitCode == 0 &&
        await _hasPatch(
          repo,
          (forked.stdout as String).trim(),
          base,
          parent,
        )) {
      return const [];
    }
    final others = const LineSplitter()
        .convert(
          await _runner.run(repo.path, [
            'rev-list',
            '--cherry-pick',
            '--right-only',
            '$parent...$base',
            '--',
          ]),
        )
        .toSet();
    final made = await _commits(repo, [parent, '^$base']);
    Future<Set<String>> paths(_Commit commit) async =>
        (await readChangedPaths(_runner, repo.path, '${commit.sha}\n')).toSet();
    Future<bool> replaced(_Commit commit) async {
      for (final other in made) {
        if (other.author != commit.author) continue;
        // Two commits of a script can have the same second.
        if (other.subject == commit.subject ||
            (await paths(
              other,
            )).intersection(await paths(commit)).isNotEmpty) {
          return true;
        }
      }
      return false;
    }

    return [
      for (final commit in gone)
        if (others.contains(commit.sha) &&
            !await replaced(commit) &&
            // A merge without changes of its own has nothing to lose.
            (!commit.merge ||
                (await _runner.run(repo.path, [
                  'diff-tree',
                  '--no-commit-id',
                  '--cc',
                  commit.sha,
                ])).isNotEmpty))
          (sha: commit.sha, subject: commit.subject),
    ];
  }

  /// Whether one commit of [parent] has everything `base..tip` changes, as
  /// after a squash merge, and [parent] did not take it back.
  Future<bool> _isIn(
    RepoLocation repo,
    String base,
    String tip,
    String parent,
  ) async {
    if (!await _hasPatch(repo, base, tip, parent)) return false;
    // `merge-tree` would run the merge drivers of the user.
    final drivers = await _git.capture(repo.path, [
      'config',
      '--get-regexp',
      r'^merge\..*\.driver$',
    ]);
    final ours = await _squashed(repo, parent, base);
    final theirs = await _squashed(repo, tip, base);
    if (drivers.exitCode == 1 && ours != null && theirs != null) {
      final merged = await _git.capture(repo.path, [
        'merge-tree',
        '--write-tree',
        '--name-only',
        '--no-messages',
        '-z',
        ours,
        theirs,
      ]);
      if (merged.exitCode case 0 || 1) {
        final [tree, ...conflicts] = (merged.stdout as String).split('\x00');
        final changed = (await _runner.run(repo.path, [
          'diff-tree',
          '-r',
          '-z',
          '--name-only',
          '--no-renames',
          ours,
          tree,
          '--',
        ])).split('\x00').where((path) => path.isNotEmpty);
        if (!changed.every(conflicts.contains)) return false;
        if (merged.exitCode == 0) return true;
      }
    }
    // The parent changed the same lines later, maybe after taking them back.
    return !await _hasPatch(repo, tip, base, parent);
  }

  /// A commit no ref names, always the same one, with the files of [tip] right
  /// after [base].
  Future<String?> _squashed(RepoLocation repo, String tip, String base) async {
    final result = await _git.capture(
      repo.path,
      ['commit-tree', '$tip^{tree}', '-p', base, '-m', 'squash'],
      environment: const {
        'GIT_AUTHOR_NAME': previewEmail,
        'GIT_AUTHOR_EMAIL': previewEmail,
        'GIT_AUTHOR_DATE': '@0 +0000',
        'GIT_COMMITTER_NAME': previewEmail,
        'GIT_COMMITTER_EMAIL': previewEmail,
        'GIT_COMMITTER_DATE': '@0 +0000',
      },
    );
    return result.exitCode == 0 ? (result.stdout as String).trim() : null;
  }

  /// Whether one commit of [parent] changes what differs from [base] to [tip].
  Future<bool> _hasPatch(
    RepoLocation repo,
    String base,
    String tip,
    String parent,
  ) async {
    final same = await _git.capture(repo.path, [
      'diff',
      '--quiet',
      '--no-ext-diff',
      base,
      tip,
      '--',
    ]);
    if (same.exitCode == 0) return false;
    final squashed = await _squashed(repo, tip, base);
    if (squashed == null) return false;
    final cherry = await _runner.run(repo.path, [
      'cherry',
      parent,
      squashed,
      base,
    ]);
    return cherry.startsWith('-');
  }

  // ---- The update ----------------------------------------------------------

  @override
  Future<StackPlan> plan(
    RepoLocation repo,
    String branch, {
    bool keepDropped = true,
  }) async {
    var trunk = branch;
    StackPlan refuse(String why) =>
        StackPlan(branch: branch, trunk: trunk, refusal: why);
    try {
      final (tips, recorded) = await (_tips(repo), recordedParents(repo)).wait;
      if (!tips.containsKey(branch)) return refuse('"$branch" is not there.');
      final parents = BranchParents(recorded, branches: tips.keys.toSet());
      final stack = parents.stackOf(branch);
      if (stack == null) return refuse('"$branch" stands on no other branch.');
      trunk = stack.trunk;
      if (inProgressOpOf(probe, repo) != InProgressOp.none) {
        return refuse(
          'Something is in progress in this repository: finish it or abort it '
          'first.',
        );
      }
      final moving = <String>{};
      for (final name in stack.branches) {
        final parent = parents[name]!.name;
        if (moving.contains(parent) ||
            !await isAncestor(_git, repo, tips[parent]!, tips[name]!)) {
          moving.add(name);
        }
      }
      final steps = <StackStep>[];
      for (final name in moving) {
        final RecordedParent(name: parent, :base) = parents[name]!;
        final tip = tips[name]!;
        final own = await _baseOf(repo, name, parent, recorded: base);
        if (own == null) {
          return refuse('"$name" and "$parent" share no history.');
        }
        final landed = own != tip && await _isIn(repo, own, tip, tips[parent]!);
        steps.add(
          StackStep(
            branch: name,
            parent: parent,
            base: landed ? tip : own,
            tip: tip,
            landed: landed,
            dropped: await _dropped(repo, own, tips[parent]!, moving),
            keepsDropped: keepDropped,
          ),
        );
      }
      return StackPlan(
        branch: branch,
        trunk: trunk,
        steps: steps,
        keepsDropped: keepDropped,
        refusal: await _refusal(repo, steps),
      );
    } on Object catch (error) {
      if (_git.readError(error) case GitReadException(:final message)) {
        return refuse(message);
      }
      rethrow;
    }
  }

  /// Why [steps] cannot run, or null when they can.
  Future<String?> _refusal(RepoLocation repo, List<StackStep> steps) async {
    if (steps.isEmpty) return null;
    final root = await _worktrees.root(repo.path);
    final trees = await GitCliRefReader(_runner).getWorktrees(repo);
    for (final StackStep(branch: name, :parent, :base, :tip, :kept) in steps) {
      final open = trees.where(
        (tree) => tree.branch == name && !p.equals(tree.path, root),
      );
      if (open.isNotEmpty) {
        return '"$name" is checked out in ${open.first.path}: switch that '
            'folder to another branch first.';
      }
      final use = await _worktrees.branchUse(repo.path, name);
      if (use != null && !use.startsWith('Checked out')) {
        return '"$name": ${use.toLowerCase()}. Finish that first.';
      }
      final merge = (await _runner.run(repo.path, [
        'rev-list',
        '--min-parents=2',
        '--max-count=1',
        '$base..$tip',
        '--',
      ])).trim();
      if (merge.isNotEmpty) {
        return '"$name" has the merge ${CommitSha(merge).short()} among its '
            'own commits, and moving it would undo the merge.';
      }
      if (kept.isEmpty) continue;
      final keptMerge = (await _runner.run(repo.path, [
        'rev-list',
        '--no-walk',
        '--min-parents=2',
        '--max-count=1',
        ...kept,
        '--',
      ])).trim();
      if (keptMerge.isNotEmpty) {
        return '"$name" cannot keep the merge '
            '${CommitSha(keptMerge).short()} that "$parent" no longer has: '
            'moving it would undo the merge.';
      }
    }
    final changed = [
      for (final entry in (await _runner.run(repo.path, [
        '--no-optional-locks',
        'status',
        '--porcelain',
        '-z',
        '--no-renames',
        '--untracked-files=no',
        '--ignore-submodules=all',
      ])).split('\x00'))
        if (entry.length > 3) entry.substring(3),
    ];
    if (changed.isEmpty) return _inTheWay(repo, root, steps);
    final rest = switch (changed.length - 1) {
      0 => '',
      1 => ' and 1 more file',
      final more => ' and $more more files',
    };
    return 'Commit or stash ${changed.first}$rest first: the update needs a '
        'folder without changes.';
  }

  /// The commits [step] makes again, the oldest first.
  Future<List<String>> _replayed(RepoLocation repo, StackStep step) async => [
    ...step.kept,
    ...const LineSplitter().convert(
      await _runner.run(repo.path, [
        'rev-list',
        '--reverse',
        '--topo-order',
        '${step.base}..${step.tip}',
        '--',
      ]),
    ),
  ];

  /// The paths the commits [steps] make again change, also those that are not
  /// there any more at the end.
  Future<List<String>> _changedOnTheWay(
    RepoLocation repo,
    List<StackStep> steps,
  ) async => readChangedPaths(
    _runner,
    repo.path,
    [
      for (final step in steps)
        for (final sha in await _replayed(repo, step)) '$sha\n',
    ].join(),
  );

  /// Refuses a file that git does not track where the update has to write one.
  Future<String?> _inTheWay(
    RepoLocation repo,
    String root,
    List<StackStep> steps,
  ) async {
    final wanted = {...await _changedOnTheWay(repo, steps)};
    for (final to in {
      for (final step in steps) ...[_ref(step.parent), step.tip],
    }) {
      final added = await _runner.run(repo.path, [
        'diff-tree',
        '-r',
        '-z',
        '--name-only',
        '--no-renames',
        '--diff-filter=A',
        'HEAD',
        to,
        '--',
      ]);
      wanted.addAll(added.split('\x00').where((path) => path.isNotEmpty));
    }
    final there = <String>{};
    for (var path in wanted) {
      // A file can also be where a folder has to go.
      while (path != '.') {
        final type = FileSystemEntity.typeSync(
          p.join(root, path),
          followLinks: false,
        );
        if (type != FileSystemEntityType.notFound) {
          if (type != FileSystemEntityType.directory || wanted.contains(path)) {
            there.add(path);
          }
          break;
        }
        path = p.posix.dirname(path);
      }
    }
    const args = ['--literal-pathspecs', 'ls-files', '--others', '-z', '--'];
    // On Windows a file git tracks can be there under a name in another case.
    for (final paths in pathBatches(args, there.toList())) {
      final untracked = (await _runner.run(root, [...args, ...paths]))
          .split('\x00')
          // A repository in the folder is not written over.
          .where((path) => path.isNotEmpty && !path.endsWith('/'));
      if (untracked.isNotEmpty) {
        return 'Git does not track ${untracked.first}, and a branch of the '
            'stack has a file with that name: move yours away first.';
      }
    }
    return null;
  }

  @override
  Future<GitResult<List<String>>> pathsOf(RepoLocation repo, StackPlan plan) =>
      _git.guard(() async {
        final paths = {...await _changedOnTheWay(repo, plan.steps)};
        for (final StackStep(:parent, :base, :tip) in plan.steps) {
          for (final to in [_ref(parent), tip]) {
            paths.addAll(
              (await _runner.run(repo.path, [
                'diff-tree',
                '-r',
                '-z',
                '--name-only',
                '--no-renames',
                base,
                to,
                '--',
              ])).split('\x00').where((path) => path.isNotEmpty),
            );
          }
        }
        return GitSuccess(paths.toList());
      });

  @override
  Future<GitResult<StackProgress>> start(
    RepoLocation repo,
    StackPlan plan,
    String point,
  ) => _guard(() async {
    if (!plan.canStart ||
        plan !=
            await this.plan(
              repo,
              plan.branch,
              keepDropped: plan.keepsDropped,
            )) {
      return _refuse(
        'The branches changed after the preview, so nothing was moved. Look at '
        'it again.',
      );
    }
    final recorded = await recordedParents(repo);
    final head = await _worktrees.head(repo.path);
    final state = _State(
      file: await _file(repo),
      point: point,
      branch: head.branch,
      head: head.sha!,
      moves: [
        for (final step in plan.steps)
          _Move(step, recorded: recorded[step.branch]?.base),
      ],
    );
    GitFailure<StackProgress> failure;
    switch (await _guard(() => _run(repo, state))) {
      case final GitSuccess<StackProgress> result:
        return result;
      case final GitFailure<StackProgress> result:
        failure = result;
    }
    return switch (await _putBack(repo, state)) {
      GitSuccess(value: final untouched) => _refuse(
        '${failure.message.trim()}\n'
        '${untouched.isEmpty ? 'Every branch is where it was.' : 'Changed or '
                  'removed meanwhile, and left as it is: '
                  '${untouched.join(', ')}.'}',
      ),
      GitFailure(:final message) => _refuse(
        '${failure.message.trim()}\nThe branches could not be put back: '
        '$message',
      ),
    };
  });

  @override
  Future<GitResult<StackProgress>> resume(RepoLocation repo) => _guard(
    () async {
      final state = _State.read(await _file(repo));
      if (state == null) return _refuse('No update of a stack is in progress.');
      if (await _rebasing(repo)) {
        return _refuse('The rebase of "${state.move.step.branch}" goes first.');
      }
      return _run(repo, state);
    },
  );

  Future<GitResult<StackProgress>> _run(RepoLocation repo, _State state) async {
    for (var i = state.index; i < state.moves.length; i++) {
      state
        ..index = i
        ..write();
      final move = state.move;
      final StackStep(:branch, :parent, :base, :kept) = move.step;
      final onto = await _sha(repo, parent);
      final tip = await _sha(repo, branch);
      // Renamed or deleted meanwhile: the branch stays as it is.
      if (onto == null || tip == null) continue;
      if (!await isAncestor(_git, repo, onto, tip)) {
        if (!await isAncestor(_git, repo, base, tip)) {
          return _refuse(
            '"$branch" was changed meanwhile, and no longer has the commit its '
            'own ones start from.',
          );
        }
        final now = StackStep(
          branch: branch,
          parent: parent,
          base: base,
          tip: tip,
          dropped: move.step.dropped,
          keepsDropped: move.step.keepsDropped,
        );
        // A file can have come there while the update was stopped.
        final root = await _worktrees.root(repo.path);
        if (await _inTheWay(repo, root, [now]) case final why?) {
          return _refuse(why);
        }
        final todo = File('${state.file.path}.todo');
        if (kept.isNotEmpty) {
          final commits = await _replayed(repo, now);
          todo.writeAsStringSync(
            commits.map((sha) => 'pick $sha\n').join(),
            flush: true,
          );
        }
        final args = [
          // None of the user's settings may add, drop or move a commit, or
          // another branch.
          '-c',
          'rebase.updateRefs=false',
          if (kept.isNotEmpty) ...['-c', 'rebase.missingCommitsCheck=ignore'],
          'rebase',
          if (kept.isNotEmpty) ...['--interactive', '--empty=drop'],
          '--no-fork-point',
          '--no-autosquash',
          '--no-autostash',
          '--no-rebase-merges',
          '--onto',
          onto,
          '--',
          base,
          branch,
        ];
        final result = await _git.capture(
          repo.path,
          args,
          environment: {
            // The list with the commits git would not take by itself.
            if (kept.isNotEmpty)
              'GIT_SEQUENCE_EDITOR': 'cp ${shellWord(todo.path)}',
          },
        );
        if (todo.existsSync()) todo.deleteSync();
        if (await _rebasing(repo)) {
          return GitSuccess(
            StackStopped(branch, await _git.listUnmergedPaths(repo)),
          );
        }
        if (result.exitCode != 0) {
          throw GitProcessException(
            args,
            result.exitCode,
            result.stderr as String,
          );
        }
      }
      move.now = await _sha(repo, branch);
      await _set(repo, branch, 'base', onto);
    }
    // The last branch is done, whatever happens from here.
    state.write();
    await _goBackTo(repo, state);
    state.file.deleteSync();
    return GitSuccess(
      StackUpdated(
        {
          for (final _Move(:step, :now) in state.moves)
            if (now != null && now != step.tip) step.branch: now,
        },
        untouched: [
          for (final _Move(:step, :now) in state.moves)
            if (now == null) step.branch,
        ],
      ),
    );
  }

  /// Checks out what was checked out before the update.
  Future<void> _goBackTo(RepoLocation repo, _State state) async {
    final head = await _worktrees.head(repo.path);
    var target = state.branch?.substring(_heads.length);
    if (target != null && await _sha(repo, target) == null) target = null;
    if (target != null
        ? head.branch == state.branch
        : head.branch == null && head.sha == state.head) {
      return;
    }
    await _runner.run(repo.path, [
      'switch',
      '--no-guess',
      '--no-overwrite-ignore',
      if (target != null) ...[
        '--',
        target,
      ] else ...[
        '--detach',
        '--',
        state.head,
      ],
    ]);
  }

  @override
  Future<GitResult<List<String>>> abort(RepoLocation repo) => _guard(() async {
    final file = await _file(repo);
    final state = _State.read(file);
    if (state != null) return _putBack(repo, state);
    if (file.existsSync()) file.deleteSync();
    return _refuse(
      'What the update did is not known any more. Its restore point in '
      'Activity still holds the branches.',
    );
  });

  /// The branches it left alone.
  Future<GitResult<List<String>>> _putBack(
    RepoLocation repo,
    _State state,
  ) async {
    if (await _rebasing(repo)) {
      await _runner.run(repo.path, ['rebase', '--abort']);
    }
    final moved = <String>[];
    final untouched = <String>[];
    final canGoOn = await _canGoOn(repo, state);
    for (final move in state.moves) {
      final StackStep(:branch, :tip) = move.step;
      final now = await _sha(repo, branch);
      if (now == tip) continue;
      final ours =
          now != null &&
          (now == move.now ||
              // The app can have stopped before it took note.
              move == state.move && await _isMoved(repo, state, now));
      if (!ours) {
        if (now == null || move.now == null || !canGoOn) {
          untouched.add(branch);
          continue;
        }
        return _refuse(
          '"$branch" has changed since the update moved it, so nothing was put '
          'back. The restore point of the update holds every branch.',
        );
      }
      moved.add('update ${_ref(branch)} $tip $now\n');
    }
    if (moved.isNotEmpty) {
      // A branch that is checked out would leave its files behind.
      await _runner.run(repo.path, [
        'switch',
        '--no-overwrite-ignore',
        '--detach',
        '--',
        state.head,
      ]);
      await _runner.runWithStdin(repo.path, [
        'update-ref',
        '-m',
        'gitopen: abort the update of the stack',
        '--stdin',
      ], moved.join());
    }
    for (final move in state.moves) {
      if (untouched.contains(move.step.branch)) continue;
      await _set(repo, move.step.branch, 'base', move.recorded);
    }
    await _goBackTo(repo, state);
    if (state.file.existsSync()) state.file.deleteSync();
    return GitSuccess(untouched);
  }

  /// Whether [now], where the branch the update is at is, is after the move.
  Future<bool> _isMoved(RepoLocation repo, _State state, String now) async {
    final _Move(:step, now: done) = state.move;
    if (done != null) return false;
    final onto = await _onto(repo, state, step);
    return onto != null && await isAncestor(_git, repo, onto, now);
  }

  /// Where the update moves the branch of [step] to.
  Future<String?> _onto(RepoLocation repo, _State state, StackStep step) async {
    for (final move in state.moves) {
      if (move.step.branch == step.parent) return move.now;
    }
    return _sha(repo, step.parent);
  }

  /// Whether nothing the person did to the branch it is at stops [resume].
  Future<bool> _canGoOn(RepoLocation repo, _State state) async {
    final tip = await _sha(repo, state.move.step.branch);
    return tip == null ||
        await isAncestor(_git, repo, state.move.step.base, tip) ||
        await _isMoved(repo, state, tip);
  }

  @override
  Future<StackPlace?> place(RepoLocation repo) async {
    final state = _State.read(await _file(repo));
    if (state == null) return null;
    final rebasing = await _rebasing(repo);
    return StackPlace(
      branches: [for (final move in state.moves) move.step.branch],
      index: state.index,
      point: state.point,
      head: state.head,
      rebasing: rebasing,
      added: rebasing ? 0 : await _added(repo, state),
    );
  }

  /// How many commits the branch it is at has after the move that are not one
  /// of those the update moves.
  Future<int> _added(RepoLocation repo, _State state) async {
    final step = state.move.step;
    final now = await _sha(repo, step.branch);
    if (now == null || now == step.tip || !await _isMoved(repo, state, now)) {
      return 0;
    }
    final onto = await _onto(repo, state, step);
    final (made, old) = await (
      _commits(repo, [now, '^$onto']),
      _commits(repo, [step.tip, '^$onto']),
    ).wait;
    final known = {for (final commit in old) (commit.author, commit.subject)};
    return made
        .where((commit) => !known.contains((commit.author, commit.subject)))
        .length;
  }

  Future<String> _gitDir(RepoLocation repo) async =>
      (await _worktrees.gitDirs(repo.path)).own;

  Future<File> _file(RepoLocation repo) async =>
      File(p.join(await _gitDir(repo), stackStateFile));

  Future<bool> _rebasing(RepoLocation repo) async =>
      rebaseFolder(await _gitDir(repo)) != null;

  /// Where [branch] is, or null when it is not there.
  Future<String?> _sha(RepoLocation repo, String branch) async {
    final args = [
      'rev-parse',
      '--verify',
      '--quiet',
      '${_ref(branch)}^{commit}',
    ];
    final result = await _git.capture(repo.path, args);
    if (result.exitCode > 1) {
      throw GitProcessException(args, result.exitCode, '${result.stderr}');
    }
    return result.exitCode == 0 ? (result.stdout as String).trim() : null;
  }

  Future<GitResult<T>> _guard<T>(Future<GitResult<T>> Function() action) =>
      _git.guard(() async {
        try {
          return await action();
        } on FileSystemException catch (error) {
          return _refuse('${error.message}: ${error.path ?? ''}');
        }
      });
}

/// The restore point of the update of a stack that waits in [gitDir], or null.
String? stackPoint(String gitDir) =>
    _State.read(File(p.join(gitDir, stackStateFile)))?.point;

/// One branch of an update, and what became of it.
final class _Move {
  _Move(this.step, {this.recorded, this.now});

  final StackStep step;

  /// The base its settings had before.
  final String? recorded;

  /// Where the update left the branch, once it is done.
  String? now;
}

/// An update as [stackStateFile] has it.
final class _State {
  _State({
    required this.file,
    required this.point,
    required this.branch,
    required this.head,
    required this.moves,
    this.index = 0,
  });

  final File file;
  final String point;

  /// Full name of the branch checked out before, or null without one.
  final String? branch;

  /// The commit checked out before.
  final String head;
  final List<_Move> moves;

  /// The one it is at.
  int index;

  _Move get move => moves[index];

  static _State? read(File file) {
    if (!file.existsSync()) return null;
    try {
      if (jsonDecode(file.readAsStringSync()) case {
        'version': 1,
        'point': final String point,
        'branch': final String? branch,
        'head': final String head,
        'index': final int index,
        'moves': final List<dynamic> moves,
      } when index >= 0 && index < moves.length) {
        return _State(
          file: file,
          point: point,
          branch: branch,
          head: head,
          index: index,
          moves: [
            for (final move in moves)
              if (move case {
                'branch': final String branch,
                'parent': final String parent,
                'base': final String base,
                'tip': final String tip,
                'landed': final bool landed,
                'recorded': final String? recorded,
                'now': final String? now,
              })
                _Move(
                  StackStep(
                    branch: branch,
                    parent: parent,
                    base: base,
                    tip: tip,
                    landed: landed,
                    dropped: _kept(move),
                  ),
                  recorded: recorded,
                  now: now,
                )
              else
                throw const FormatException('Not a move'),
          ],
        );
      }
    } on FormatException {
      // Edited by hand.
    }
    return null;
  }

  /// The commits [move] keeps; an update of an older version has none.
  static List<DroppedCommit> _kept(Map<dynamic, dynamic> move) => [
    if (move['kept'] case final kept?)
      if (kept case final List<dynamic> shas)
        for (final sha in shas)
          if (sha is String)
            (sha: sha, subject: '')
          else
            throw const FormatException('Not a commit')
      else
        throw const FormatException('Not a list'),
  ];

  /// Puts the update on disk, all at once: the app can stop any time.
  void write() {
    File('${file.path}.new')
      ..writeAsStringSync(
        jsonEncode({
          'version': 1,
          'point': point,
          'branch': branch,
          'head': head,
          'index': index,
          'moves': [
            for (final _Move(:step, :recorded, :now) in moves)
              {
                'branch': step.branch,
                'parent': step.parent,
                'base': step.base,
                'tip': step.tip,
                'landed': step.landed,
                'kept': step.kept,
                'recorded': recorded,
                'now': now,
              },
          ],
        }),
        flush: true,
      )
      ..renameSync(file.path);
  }
}
