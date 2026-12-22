import 'dart:io';

import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_cli_log_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:path/path.dart' as p;

const _unreadableCommitMessage = GitFailure<RebaseOutcome>(
  GitErrorKind.invalidArgument,
  'Could not read the original commit message as UTF-8.',
);

/// The conflict-bearing sequencing commands (merge, rebase, cherry-pick,
/// revert) plus their abort/continue flow control and the merge preview.
/// These capture stdout+stderr (git reports CONFLICT on stdout) and map the
/// outcome to the typed `*Outcome` variants.  Moved verbatim from
/// `GitCliWriteOperations`.
final class GitCliSequencerWriter {
  GitCliSequencerWriter(this._git);
  final GitResultRunner _git;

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
    args.addAll(['--', ref]);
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
  Future<GitResult<CommitSha>> mergeContinue(RepoLocation r) =>
      _git.runThenHead(r, ['merge', '--continue']);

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

  Future<GitResult<RebaseOutcome>> rebase(
    RepoLocation r,
    String upstream,
  ) => _git.guard(() async {
    final args = ['rebase', '--', upstream];
    final result = await _git.capture(r.path, args);
    final out = result.stdout.toString();
    final err = result.stderr.toString();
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
  });

  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    CommitSha onto,
    List<RebaseTodoEntry> plan,
  ) => _git.guard(() async {
    try {
      for (final entry in plan) {
        if (entry.action == RebaseTodoAction.reword) {
          await readEditableCommitMessage(_git.runner, r, entry.sha);
        }
      }
    } on FormatException {
      return _unreadableCommitMessage;
    }
    // Build the todo text — one line per entry, oldest-first, exactly as git
    // writes its own todo file. `drop` is emitted explicitly so the rebase is
    // self-documenting (omitting the line would also drop the commit).
    final todo = StringBuffer();
    for (final e in plan) {
      final verb = switch (e.action) {
        RebaseTodoAction.pick => 'pick',
        RebaseTodoAction.reword => 'reword',
        RebaseTodoAction.squash => 'squash',
        RebaseTodoAction.fixup => 'fixup',
        RebaseTodoAction.drop => 'drop',
      };
      todo.writeln('$verb ${e.sha.value}');
    }
    return _scriptedRebase(
      r,
      onto.value,
      todo.toString(),
      editorMessages: plannedEditorMessages(plan),
    );
  });

  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
  ) async {
    final List<String> later;
    try {
      await readEditableCommitMessage(_git.runner, r, sha);
      // Commits after the target, oldest-first — they are replayed as picks.
      final raw = await _git.runner.run(r.path, [
        'rev-list',
        '--reverse',
        '${sha.value}..HEAD',
      ]);
      // Probing `sha^` up front gives a clean failure for the root commit
      // instead of a half-started rebase.
      await _git.runner.run(r.path, ['rev-parse', '--verify', '${sha.value}^']);
      later = raw.split('\n').where((l) => l.isNotEmpty).toList();
    } on GitProcessException catch (e) {
      return GitFailure(_git.classify(e), e.stderr, e.stderr);
    } on FormatException {
      return _unreadableCommitMessage;
    }
    final todo = StringBuffer()..writeln('reword ${sha.value}');
    for (final c in later) {
      todo.writeln('pick $c');
    }
    return _scriptedRebase(
      r,
      '${sha.value}^',
      todo.toString(),
      editorMessages: [message],
    );
  }

  Future<GitResult<RebaseOutcome>> editAtCommit(
    RepoLocation r,
    CommitSha sha,
  ) async {
    final List<String> later;
    try {
      final raw = await _git.runner.run(r.path, [
        'rev-list',
        '--reverse',
        '${sha.value}..HEAD',
      ]);
      await _git.runner.run(r.path, ['rev-parse', '--verify', '${sha.value}^']);
      later = raw.split('\n').where((l) => l.isNotEmpty).toList();
    } on GitProcessException catch (e) {
      return GitFailure(_git.classify(e), e.stderr, e.stderr);
    }
    final todo = StringBuffer()..writeln('edit ${sha.value}');
    for (final c in later) {
      todo.writeln('pick $c');
    }
    return _scriptedRebase(r, '${sha.value}^', todo.toString());
  }

  /// Runs `git rebase -i <onto>` with a fully scripted todo list (no editor
  /// prompts). [editorMessages] is the ordered list of commit-message stops
  /// the todo raises (reword lines and squash groups, see
  /// [plannedEditorMessages]); a `null` slot keeps the message git proposes
  /// at that stop.
  Future<GitResult<RebaseOutcome>> _scriptedRebase(
    RepoLocation r,
    String onto,
    String todoText, {
    List<String?> editorMessages = const [],
  }) => _git.guard(() async {
    // Write the scripted todo to a temp file. Git invokes
    //   sh -c "$GIT_SEQUENCE_EDITOR <git-todo-path>"
    // so we set GIT_SEQUENCE_EDITOR to a `cp` that overwrites git's todo file
    // with ours. Forward-slash paths keep Git-for-Windows' bundled `sh` happy.
    final tmpDir = Directory.systemTemp.createTempSync('gitopen-irebase-');
    final todoFile = File(p.join(tmpDir.path, 'todo'))
      ..writeAsStringSync(todoText);
    final todoPosix = todoFile.path.replaceAll(r'\', '/');

    // Editor strategy: git invokes `sh -c "$GIT_EDITOR <msg-path>"` once per
    // message stop, in todo order. A generated script pops numbered message
    // files (msg-0, msg-1, …) driven by a counter file; a missing file keeps
    // git's proposed message (the `null` slots). With no stops at all a
    // no-op `true` editor suffices. (GIT_EDITOR wins over core.editor.)
    var editor = 'true';
    if (editorMessages.isNotEmpty) {
      final dirPosix = tmpDir.path.replaceAll(r'\', '/');
      for (var i = 0; i < editorMessages.length; i++) {
        final message = editorMessages[i];
        if (message == null) continue;
        File(p.join(tmpDir.path, 'msg-$i')).writeAsStringSync(
          message.endsWith('\n') ? message : '$message\n',
        );
      }
      File(p.join(tmpDir.path, 'counter')).writeAsStringSync('0');
      File(p.join(tmpDir.path, 'editor.sh')).writeAsStringSync(
        '#!/bin/sh\n'
        "n=\$(cat '$dirPosix/counter')\n"
        "echo \$((n+1)) > '$dirPosix/counter'\n"
        'if [ -f "$dirPosix/msg-\$n" ]; then cp "$dirPosix/msg-\$n" "\$1"; fi\n',
      );
      editor = "sh '$dirPosix/editor.sh'";
    }

    final args = <String>[
      if (editorMessages.any((message) => message != null)) ...[
        '-c',
        'i18n.commitEncoding=UTF-8',
      ],
      'rebase',
      '-i',
      '--',
      onto,
    ];

    final env = {
      // The trailing space lets git append the todo path as a second argument:
      //   cp "<ourtodo>" <git-todo-path>
      'GIT_SEQUENCE_EDITOR': "cp '$todoPosix' ",
      'GIT_EDITOR': editor,
    };

    try {
      final result = await _git.capture(r.path, args, environment: env);
      final out = result.stdout.toString();
      final err = result.stderr.toString();
      if (result.exitCode == 0) {
        // A todo with an `edit` line exits 0 while the rebase is still in
        // progress, stopped at that commit.
        const probe = IoGitDirProbe();
        if (probe.dirExists(r, 'rebase-merge') ||
            probe.dirExists(r, 'rebase-apply')) {
          return const GitSuccess(RebaseStoppedForEdit());
        }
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
      try {
        tmpDir.deleteSync(recursive: true);
      } on Object {
        // Best-effort cleanup; ignore failures (e.g. locked files on Windows).
      }
    }
  });

  Future<GitResult<void>> rebaseAbort(RepoLocation r) =>
      _git.runVoid(r, ['rebase', '--abort']);

  Future<GitResult<CommitSha>> rebaseContinue(RepoLocation r) =>
      _git.runThenHead(r, ['rebase', '--continue']);

  Future<GitResult<void>> rebaseSkip(RepoLocation r) =>
      _git.runVoid(r, ['rebase', '--skip']);

  Future<GitResult<CherryPickOutcome>> cherryPick(
    RepoLocation r,
    CommitSha sha,
  ) => _git.guard(() async {
    // Capture stdout for conflict detection (git may write CONFLICT to
    // stdout).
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

  Future<GitResult<CommitSha>> cherryPickContinue(RepoLocation r) =>
      _git.runThenHead(r, ['cherry-pick', '--continue']);

  Future<GitResult<RevertOutcome>> revert(
    RepoLocation r,
    CommitSha sha,
  ) => _git.guard(() async {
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

  Future<GitResult<CommitSha>> revertContinue(RepoLocation r) =>
      _git.runThenHead(r, ['revert', '--continue', '--no-edit']);
}
