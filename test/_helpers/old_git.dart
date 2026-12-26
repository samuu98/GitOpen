import 'dart:io';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';

/// The installed git, answering as version 2.30 does to options added later.
final class OldGitRunner extends GitProcessRunner {
  static const _later = [
    ['worktree', 'list', '-z'],
    ['rebase', '--no-update-refs'],
    ['stash', 'show', '--include-untracked'],
    ['symbolic-ref', '--no-recurse'],
  ];

  @override
  Future<ProcessResult> capture(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    Duration? timeout,
    Future<void>? cancel,
    List<int>? input = const [],
  }) async {
    for (final command in _later) {
      if (command.every(args.contains)) {
        return ProcessResult(
          0,
          129,
          '',
          "error: unknown option `${command.last}'\nusage: git $command",
        );
      }
    }
    // rev-parse prints an option it does not know.
    const absolute = '--path-format=absolute';
    final echoed = args.contains(absolute);
    final result = await super.capture(
      workingDir,
      [
        for (final arg in args)
          if (arg != absolute) arg,
      ],
      environment: environment,
      timeout: timeout,
      cancel: cancel,
      input: input,
    );
    return echoed
        ? ProcessResult(
            result.pid,
            result.exitCode,
            '$absolute\n${result.stdout}',
            result.stderr,
          )
        : result;
  }
}
