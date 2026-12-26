import 'dart:async';
import 'dart:io';

import 'package:gitopen/infrastructure/git/git_cli_repo_glance_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

/// Runs git with nobody there to answer: whatever would ask for a name, a
/// password or a passphrase fails instead, in a window or in a terminal.
/// Saved credentials work as always.
final class UnattendedGitRunner extends GitProcessRunner {
  UnattendedGitRunner({required Future<void> stop, super.executable})
    : _stopped = stop;

  /// Ends what runs, and what is still to start.
  final Future<void> _stopped;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) async {
    final process = await super.start(
      workingDir,
      args,
      environment: {
        ...environment,
        ...onlyIn(workingDir),
        'GIT_TERMINAL_PROMPT': '0',
        // Git Credential Manager.
        'GCM_INTERACTIVE': 'never',
        // Empty wins over core.askPass and SSH_ASKPASS.
        'GIT_ASKPASS': '',
        if (args.contains('fetch'))
          'GIT_SSH_COMMAND': ?await _silentSsh(
            workingDir,
            environment['GIT_SSH_COMMAND'],
          ),
      },
      startProcess: startProcess,
    );
    unawaited(_stopped.then((_) => end(process)));
    return process;
  }

  /// The ssh that git would run, told not to ask. Null leaves it to git.
  Future<String?> _silentSsh(String workingDir, String? chosen) async {
    final command =
        chosen ??
        Platform.environment['GIT_SSH_COMMAND'] ??
        await _configuredSsh(workingDir) ??
        (Platform.environment.containsKey('GIT_SSH') ? null : 'ssh');
    if (command == null) return null;
    return command.toLowerCase().contains('plink')
        ? '$command -batch'
        : '$command -o BatchMode=yes';
  }

  Future<String?> _configuredSsh(String workingDir) async {
    final result =
        await GitProcessRunner(
          executable: executable,
        ).capture(workingDir, [
          'config',
          '--get',
          'core.sshCommand',
        ], cancel: _stopped);
    final command = (result.stdout as String).trim();
    return command.isEmpty ? null : command;
  }
}
