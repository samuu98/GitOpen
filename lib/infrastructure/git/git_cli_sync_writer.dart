import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_progress_parser.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';

/// The remote-syncing streaming commands (fetch/pull/push/clone) with
/// progress parsing and in-app credential injection.  Moved verbatim from
/// `GitCliWriteOperations`.
final class GitCliSyncWriter {
  GitCliSyncWriter(this._runner);
  final GitProcessRunner _runner;

  Stream<GitProgress> fetch(
    RepoLocation r, {
    String? remote,
    bool all = false,
    AuthSpec? auth,
  }) async* {
    final args = <String>['fetch', '--prune', '--progress'];
    if (all) {
      args.add('--all');
    } else if (remote != null) {
      args.addAll(['--', remote]);
    }
    await for (final p in _runProgressStream(
      r.path,
      args,
      auth: auth,
    )) {
      yield p;
    }
  }

  Stream<GitProgress> fetchRefspec(
    RepoLocation r,
    String remote,
    String refspec, {
    AuthSpec? auth,
  }) async* {
    final args = <String>['fetch', '--progress', '--', remote, refspec];
    await for (final p in _runProgressStream(
      r.path,
      args,
      auth: auth,
    )) {
      yield p;
    }
  }

  Stream<GitProgress> pull(
    RepoLocation r,
    PullStrategy strategy, {
    AuthSpec? auth,
  }) async* {
    final args = <String>['pull', '--progress'];
    switch (strategy) {
      case PullStrategy.ffOnly:
        args.add('--ff-only');
      case PullStrategy.merge:
        args.add('--no-rebase');
      case PullStrategy.rebase:
        args.add('--rebase');
    }
    await for (final p in _runProgressStream(r.path, args, auth: auth)) {
      yield p;
    }
  }

  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool forceWithLease = false,
    bool pushTags = false,
    AuthSpec? auth,
  }) async* {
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
    if (forceWithLease) args.add('--force-with-lease');
    if (pushTags) args.add('--tags');
    if (remote != null) {
      args.addAll(['--', remote]);
      if (ref != null) args.add('$ref:$ref');
    }
    await for (final p in _runProgressStream(
      r.path,
      args,
      auth: auth,
    )) {
      yield p;
    }
  }

  Stream<GitProgress> clone(
    String url,
    String destination, {
    AuthSpec? auth,
  }) async* {
    // A credential typed in the URL must reach neither the process list nor
    // the new repository's configuration.
    final (url: cleanUrl, auth: urlAuth) = splitUrlCredential(url);
    final args = ['clone', '--progress', '--', cleanUrl, destination];
    if (urlAuth != null && isPlainHttp(cleanUrl)) {
      throw GitProcessException(args, 128, plainHttpMessage);
    }
    await for (final p in _runProgressStream(
      '.',
      args,
      auth: urlAuth ?? auth,
      url: cleanUrl,
    )) {
      yield p;
    }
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
  }) async* {
    final target = await GitResultRunner(_runner).remoteBranch(r, remoteRef);
    final ref = 'refs/heads/${target.branch}';
    final args = [
      'push',
      '--progress',
      '--force-with-lease=$ref:$expected',
      '--',
      target.remote,
      '$from:$ref',
    ];
    await for (final p in _runProgressStream(
      r.path,
      args,
      auth: auth,
    )) {
      yield p;
    }
  }

  Stream<GitProgress> _runProgressStream(
    String cwd,
    List<String> args, {
    AuthSpec? auth,
    String? url,
  }) async* {
    final helper = CredentialHelper.setup(auth, url: url);
    // The helper's `-c key=value` overrides must come before the subcommand.
    final effectiveArgs = [...helper.extraArgs, ...args];
    appLog.d(
      'git[progress] auth=${auth?.runtimeType ?? 'none'} '
      'env_keys=${helper.env.keys.toList()} '
      'cmd: git ${redactSecrets(effectiveArgs.join(' '))}',
    );
    final stderrBuf = StringBuffer();
    Process? proc;
    try {
      proc = await _runner.start(cwd, effectiveArgs, environment: helper.env);
      // Drain stdout so the process never blocks on a full pipe; awaited
      // before exitCode below so no output is lost to a race on exit.
      final stdoutDrained = proc.stdout.drain<void>();
      await for (final line
          in proc.stderr
              .transform(gitOutputDecoder)
              .transform(const LineSplitter())) {
        final parsed = GitProgressParser.parse(line);
        if (parsed != null) {
          yield parsed;
        } else {
          // Non-progress stderr lines — usually error messages. Keep them
          // for the exception in case the process exits non-zero.
          stderrBuf.writeln(line);
        }
      }
      await stdoutDrained;
      final exit = await proc.exitCode;
      if (exit != 0) {
        final stderr = redactSecrets(stderrBuf.toString().trim());
        appLog.w('git[progress] exit=$exit stderr=$stderr');
        throw GitProcessException(effectiveArgs, exit, stderr);
      }
      appLog.d('git[progress] exit=0');
    } finally {
      // If the consumer cancelled the stream mid-flight (the user hit Cancel),
      // the process is still running — kill it. No-op if it already exited.
      proc?.kill();
    }
  }
}
