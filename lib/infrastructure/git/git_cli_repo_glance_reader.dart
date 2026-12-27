import 'dart:async';
import 'dart:io';

import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_repo_overview_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_status_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:path/path.dart' as p;

final class GitCliRepoGlanceReader implements RepoGlanceReader {
  GitCliRepoGlanceReader({
    required GitProcessRunner runner,
    this.timeout = const Duration(seconds: 20),
  }) : _runner = runner;

  final GitProcessRunner _runner;

  /// How long each step may take before the repository counts as too slow.
  final Duration timeout;

  @override
  Future<RepoGlance> read(RepoLocation repo, {Future<void>? cancel}) async {
    try {
      final trouble = await _troubleOf(repo.path).timeout(timeout);
      if (trouble != null) return RepoUnreadable(repo, trouble, repo.path);

      final runner = _ReadingRunner(_runner, timeout, cancel);
      final overview = GitCliRepoOverviewReader(runner: runner);
      final status = await GitCliStatusReader(runner).getStatus(repo);
      final operation = inProgressOpOf(const IoGitDirProbe(), repo);
      return RepoSeen(
        repo,
        branch: status.currentBranch,
        headSha: status.headSha,
        isDetached: status.isDetached,
        upstream: status.upstream,
        isUpstreamGone: status.isUpstreamGone,
        changed: status.changedFileCount,
        ahead: status.ahead,
        behind: status.behind,
        lastFetch: await overview.lastFetch(repo),
        hasRemote:
            status.upstream != null ||
            (await runner.run(repo.path, ['remote'])).trim().isNotEmpty,
        operation: operation,
        step: operation == InProgressOp.rebase
            ? await overview.operationStep(repo)
            : null,
      );
    } on TimeoutException catch (error) {
      return RepoUnreadable(repo, RepoTrouble.slow, '$error');
    } on PathNotFoundException catch (error) {
      return RepoUnreadable(repo, RepoTrouble.missing, error.message);
    } on PathAccessException catch (error) {
      return RepoUnreadable(repo, RepoTrouble.denied, error.message);
    } on GitProcessException catch (error) {
      return RepoUnreadable(repo, _troubleIn(error), error.stderr.trim());
    } on Object catch (error) {
      return RepoUnreadable(repo, RepoTrouble.other, '$error');
    }
  }

  @override
  Future<bool> hasRemote(RepoLocation repo) async {
    final runner = _ReadingRunner(_runner, timeout, null);
    return (await runner.run(repo.path, ['remote'])).trim().isNotEmpty;
  }

  /// What is wrong with the folder itself. Git would look for a repository
  /// above it instead.
  static Future<RepoTrouble?> _troubleOf(String path) async {
    // Unlike exists(), it tells a folder that is gone from a closed one.
    await Directory(path).list().isEmpty;
    Future<bool> has(String name) async =>
        // A dead network folder must not hold the window.
        // ignore: avoid_slow_async_io
        await FileSystemEntity.type(p.join(path, name)) !=
        FileSystemEntityType.notFound;
    if (await has('.git')) return null;
    return await has('HEAD') && await has('objects')
        ? RepoTrouble.bare
        : RepoTrouble.notARepository;
  }

  static RepoTrouble _troubleIn(GitProcessException error) {
    final said = error.stderr.toLowerCase();
    if (error.exitCode == -1 && said.contains('timed out')) {
      return RepoTrouble.slow;
    }
    if (said.contains('must be run in a work tree')) return RepoTrouble.bare;
    if (said.contains('not a git repository')) {
      return RepoTrouble.notARepository;
    }
    if (said.contains('dubious ownership')) return RepoTrouble.notTrusted;
    if (said.contains('permission denied')) return RepoTrouble.denied;
    return RepoTrouble.other;
  }
}

/// Runs every command so that it takes no lock, ends in time and stops when
/// nobody waits for it any more.
final class _ReadingRunner extends GitProcessRunner {
  _ReadingRunner(this._runner, this._timeout, this._cancel);

  final GitProcessRunner _runner;
  final Duration _timeout;
  final Future<void>? _cancel;

  @override
  Future<void> end(Process process) => _runner.end(process);

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) => _runner.start(
    workingDir,
    args,
    environment: {...environment, ...onlyIn(workingDir)},
    startProcess: startProcess,
  );

  @override
  Future<String> run(
    String workingDir,
    List<String> args, {
    Duration? timeout,
    Future<void>? cancel,
  }) => super.run(
    workingDir,
    ['--no-optional-locks', ...args],
    timeout: timeout ?? _timeout,
    cancel: cancel ?? _cancel,
  );
}

/// Keeps git from taking a repository above [folder] for the one in it.
Map<String, String> onlyIn(String folder) => {
  'GIT_CEILING_DIRECTORIES': p.dirname(p.absolute(folder)),
};
