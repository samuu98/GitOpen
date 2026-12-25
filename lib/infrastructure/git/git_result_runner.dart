import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

/// Shared plumbing for the CLI write collaborators: maps process failures to
/// classified [GitFailure]s and centralises the capture/HEAD/unmerged-paths
/// helpers the sequencing commands repeat.  Moved verbatim from
/// `GitCliWriteOperations`.
final class GitResultRunner {
  GitResultRunner(this.runner);
  final GitProcessRunner runner;

  /// Runs [args] in [r] and returns success, mapping any process failure to a
  /// classified [GitFailure]. Collapses the repeated try/run/catch block used
  /// by the many fire-and-forget git commands.
  Future<GitResult<void>> runVoid(RepoLocation r, List<String> args) =>
      guard(() async {
        await runner.run(r.path, args);
        return const GitSuccess(null);
      });

  Future<GitResult<void>> runPaths(
    RepoLocation repo,
    List<String> args,
    List<String> paths,
  ) {
    if (paths.isEmpty) return Future.value(const GitSuccess(null));
    if (invalidPaths(paths)) return Future.value(invalidPathFailure);
    return guard(() async {
      await runner.runWithStdin(repo.path, [
        '--literal-pathspecs',
        ...args,
        '--pathspec-from-file=-',
        '--pathspec-file-nul',
      ], '${paths.join('\x00')}\x00');
      return const GitSuccess(null);
    });
  }

  /// Runs [args] in [r] then resolves the new HEAD, returning it as a
  /// [CommitSha]. Used by the commands that report the commit they produced.
  Future<GitResult<CommitSha>> runThenHead(
    RepoLocation r,
    List<String> args, {
    AuthSpec? auth,
  }) => guard(() async {
    final result = await capture(r.path, args, auth: auth);
    if (result.exitCode != 0) {
      throw GitProcessException(args, result.exitCode, result.stderr as String);
    }
    return GitSuccess(CommitSha(await head(r)));
  });

  /// Resolves the current HEAD sha of [r].
  Future<String> head(RepoLocation r) async =>
      (await runner.run(r.path, ['rev-parse', 'HEAD'])).trim();

  /// [ref] as a person writes it, `main` for `refs/heads/main`, or a longer
  /// name when that one could be a tag. Git repeats it in its messages.
  Future<String> nameOf(RepoLocation r, String ref) async {
    if (!ref.startsWith('refs/')) return ref;
    final result = await capture(r.path, shortNameOf(ref));
    return result.exitCode == 0 ? (result.stdout as String).trim() : ref;
  }

  static List<String> shortNameOf(String ref) => [
    'rev-parse',
    '--abbrev-ref=strict',
    ref,
  ];

  /// Runs [args], capturing both stdout and stderr. The
  /// sequencing commands (merge/rebase/cherry-pick/revert) need stdout for
  /// conflict detection, which the exception-throwing runner discards. The
  /// filters and hooks git starts can sign in with [auth].
  Future<ProcessResult> capture(
    String cwd,
    List<String> args, {
    Map<String, String> environment = const {},
    AuthSpec? auth,
  }) {
    final helper = CredentialHelper.setup(auth, host: runner.hostEnvironment);
    return runner.capture(
      cwd,
      [...helper.extraArgs, ...args],
      environment: {...helper.env, ...environment},
    );
  }

  Future<GitResult<T>> guard<T>(Future<GitResult<T>> Function() action) async {
    try {
      return await action();
    } on GitProcessException catch (error) {
      return GitFailure(classify(error), error.stderr, error.stderr);
    }
  }

  Future<void> checkBranchName(RepoLocation repo, String name) async {
    final args = ['check-ref-format', '--branch', name];
    if (invalidPaths([name]) ||
        (await runner.run(repo.path, args)).trim() != name) {
      throw GitProcessException(args, -1, 'Invalid Git branch name: $name');
    }
  }

  Future<({String remote, String branch})> remoteBranch(
    RepoLocation repo,
    String name,
  ) async {
    const args = ['remote'];
    final remotes = const LineSplitter().convert(
      await runner.run(repo.path, args),
    );
    final remote = remoteNameForBranch(name, remotes);
    if (remote == null ||
        name.length <= remote.length + 1 ||
        invalidPaths([name])) {
      throw GitProcessException(args, -1, 'Unknown remote branch: $name');
    }
    return (remote: remote, branch: name.substring(remote.length + 1));
  }

  /// Lists the unique paths git reports as unmerged via `ls-files --unmerged`,
  /// which always exits 0. Each NUL-delimited record is
  /// `<mode> <sha> <stage>` then a tab then the path; we take the path after
  /// the tab and de-duplicate across the (up to three) stage entries per file.
  Future<List<String>> listUnmergedPaths(RepoLocation r) async {
    final raw = await runner.run(r.path, ['ls-files', '--unmerged', '-z']);
    return raw
        .split('\x00')
        .where((l) => l.isNotEmpty)
        .map((l) => l.substring(l.indexOf('\t') + 1))
        .toSet()
        .toList();
  }

  /// What a reader gives for [error]: the words of git without the command, or
  /// [error] itself when it is of another kind.
  Object readError(Object error) => switch (error) {
    // Reads that ran together: each error stands at the place of its read.
    ParallelWaitError(:final errors) => readError(
      switch (errors) {
        (final AsyncError? a, final AsyncError? b) => [a, b],
        (final AsyncError? a, final AsyncError? b, final AsyncError? c) => [
          a,
          b,
          c,
        ],
        (
          final AsyncError? a,
          final AsyncError? b,
          final AsyncError? c,
          final AsyncError? d,
        ) =>
          [a, b, c, d],
        _ => errors as List<AsyncError?>,
      }.nonNulls.first.error,
    ),
    GitProcessException() => GitReadException(
      classify(error),
      error.stderr.trim(),
    ),
    FileSystemException(:final message) => GitReadException(
      GitErrorKind.other,
      message,
    ),
    _ => error,
  };

  GitErrorKind classify(GitProcessException e) {
    final s = e.stderr.toLowerCase();
    // First: what follows is a list of files, whose names can have any word.
    if (s.contains('would be overwritten')) {
      return GitErrorKind.dirtyWorkingTree;
    }
    // Auth detection reuses the shared classifier's specific phrases, so the
    // old `contains('auth')` no longer matches the word "author" in commit
    // errors. Bare `401` is kept as an extra signal.
    if (const AuthFailureClassifier().classify(e.stderr) != null ||
        s.contains('401')) {
      return GitErrorKind.auth;
    }
    if (s.contains('network') ||
        s.contains('could not resolve') ||
        s.contains('connection')) {
      return GitErrorKind.network;
    }
    if (s.contains('non-fast-forward') || s.contains('rejected')) {
      return GitErrorKind.nonFastForward;
    }
    if (s.contains('conflict')) return GitErrorKind.conflict;
    if (s.contains('unknown revision') ||
        s.contains('not a valid ref') ||
        s.contains('not a tree object') ||
        s.contains('bad revision')) {
      return GitErrorKind.unknownRef;
    }
    return GitErrorKind.other;
  }
}

bool invalidPaths(Iterable<String> paths) =>
    paths.any((p) => p.isEmpty || p.contains('\x00') || p.contains('\uFFFD'));

const invalidPathFailure = GitFailure<void>(
  GitErrorKind.invalidArgument,
  'A selected path cannot be passed to Git losslessly.',
);

/// Keep room for quoting and Git's own child-command arguments on Windows.
/// UTF-8 byte length also bounds the UTF-16 code units used by CreateProcess.
Iterable<List<String>> pathBatches(
  List<String> args,
  List<String> paths,
) sync* {
  const limit = 24000;
  final overhead = _quotedLength(args) + 2048;
  var batch = <String>[];
  var size = overhead;
  for (final path in paths) {
    final length = utf8.encode(path).length * 2 + 3;
    if (size + length > limit && batch.isNotEmpty) {
      yield batch;
      batch = <String>[];
      size = overhead;
    }
    batch.add(path);
    size += length;
  }
  if (batch.isNotEmpty) yield batch;
}

int _quotedLength(List<String> args) =>
    args.fold(0, (total, arg) => total + utf8.encode(arg).length * 2 + 3);
