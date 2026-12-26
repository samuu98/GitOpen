import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git_lfs/git_lfs_models.dart';
import 'package:gitopen/application/git_lfs/git_lfs_operations.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_remote_url_reader.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git_lfs/git_lfs_parsers.dart';
import 'package:path/path.dart' as p;

/// Git LFS CLI adapter. All commands run `git lfs ...` through the shared
/// process runner; install is always `--local` so a missing global hook
/// setup is never mutated behind the user's back.
final class GitCliLfsOperations implements GitLfsOperations {
  GitCliLfsOperations({
    GitProcessRunner? runner,
    GitProcessStarter? startProcess,
  }) : _runner = runner ?? GitProcessRunner(),
       _git = GitResultRunner(runner ?? GitProcessRunner()),
       _startProcess = startProcess;

  final GitProcessRunner _runner;
  final GitResultRunner _git;
  final GitProcessStarter? _startProcess;

  @override
  Future<GitLfsStatus> status(RepoLocation repo) async {
    try {
      final versionRaw = await _runner.run(repo.path, ['lfs', 'version']);
      final version = parseGitLfsVersion(versionRaw);
      var configured = false;
      try {
        final clean = await _runner.run(repo.path, [
          'config',
          '--local',
          '--get',
          'filter.lfs.clean',
        ]);
        configured = clean.contains('git-lfs');
      } on GitProcessException {
        configured = false;
      }
      return GitLfsStatus(
        isInstalled: true,
        version: version,
        isRepoConfigured: configured,
        hasAttributes: File(p.join(repo.path, '.gitattributes')).existsSync(),
      );
    } on GitProcessException catch (e) {
      if (e.stderr.contains('not a git command')) {
        return const GitLfsStatus(
          isInstalled: false,
          version: null,
          isRepoConfigured: false,
          hasAttributes: false,
        );
      }
      rethrow;
    }
  }

  /// Reads the root `.gitattributes` instead of shelling out: `git lfs
  /// track --list` does not exist (git-lfs 3.7 rejects the flag) and the
  /// bare `git lfs track` listing drops the attribute string the UI shows.
  /// `git lfs track <pattern>` writes to the root file, so this stays in
  /// sync with every mutation the app can make.
  @override
  Future<List<GitLfsTrackedPattern>> trackedPatterns(RepoLocation repo) async {
    final file = File(p.join(repo.path, '.gitattributes'));
    if (!file.existsSync()) return const [];
    return parseGitLfsTrackList(await file.readAsString());
  }

  @override
  Future<List<GitLfsFile>> files(RepoLocation repo) async => parseGitLfsLsFiles(
    await _runner.run(repo.path, ['lfs', 'ls-files', '--long', '--size']),
  );

  @override
  Future<GitResult<void>> installLocal(RepoLocation repo) =>
      _git.runVoid(repo, ['lfs', 'install', '--local']);

  @override
  Future<GitResult<void>> track(RepoLocation repo, String pattern) =>
      _git.runVoid(repo, ['lfs', 'track', pattern]);

  @override
  Future<GitResult<void>> untrack(RepoLocation repo, String pattern) =>
      _git.runVoid(repo, ['lfs', 'untrack', pattern]);

  @override
  Stream<GitProgress> fetch(RepoLocation repo, {AuthSpec? auth}) =>
      _runLfsProgress(repo, () => ['lfs', 'fetch'], auth: auth);

  @override
  Stream<GitProgress> pull(RepoLocation repo, {AuthSpec? auth}) =>
      _runLfsProgress(repo, () => ['lfs', 'pull'], auth: auth);

  @override
  Stream<GitProgress> push(RepoLocation repo, {AuthSpec? auth}) =>
      _runLfsProgress(repo, () async {
        final remote = await GitRemoteUrlReader(
          runner: _runner,
        ).defaultPushRemote(repo);
        final head = await _runner.run(repo.path, [
          'rev-parse',
          '--symbolic-full-name',
          'HEAD',
        ]);
        return ['lfs', 'push', remote, head.trim()];
      }, auth: auth);

  /// Streams every output line of a `git lfs` sync command as a progress
  /// event. LFS reports transfer progress on stdout (unlike git itself,
  /// which uses stderr), so both pipes are surfaced.
  ///
  /// Cancelling the subscription ends the command with everything it started,
  /// also while it says nothing, and completes once they have ended.
  Stream<GitProgress> _runLfsProgress(
    RepoLocation repo,
    FutureOr<List<String>> Function() buildArgs, {
    AuthSpec? auth,
  }) {
    final out = StreamController<GitProgress>();
    Process? running;
    Future<void>? finished;
    var cancelled = false;

    Future<void> run() async {
      final args = await buildArgs();
      if (cancelled) return;
      final helper = CredentialHelper.setup(auth);
      final effectiveArgs = [...helper.extraArgs, ...args];
      final proc = await _runner.start(
        repo.path,
        effectiveArgs,
        environment: helper.env,
        startProcess: _startProcess,
      );
      running = proc;
      if (cancelled) await _runner.stop(proc, repoDir: repo.path);
      final stderrBuf = StringBuffer();
      Future<void> surface(Stream<List<int>> pipe, {StringBuffer? keep}) => pipe
          .transform(gitOutputDecoder)
          .transform(const LineSplitter())
          .forEach((line) {
            keep?.writeln(line);
            if (cancelled || line.trim().isEmpty) return;
            out.add(GitProgress(phase: line, rawLine: line));
          });
      await (surface(proc.stdout), surface(proc.stderr, keep: stderrBuf)).wait;
      final exit = await proc.exitCode;
      running = null;
      if (cancelled || exit == 0) return;
      throw GitProcessException(
        effectiveArgs,
        exit,
        stderrBuf.toString().trim(),
      );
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
        if (proc != null) await _runner.stop(proc, repoDir: repo.path);
        // A process that detached itself can keep the pipes open for good.
        await finished?.timeout(const Duration(seconds: 10), onTimeout: () {});
      };
    return out.stream;
  }
}
