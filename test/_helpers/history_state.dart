import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';

import 'git_sandbox.dart';

/// Where [repo] is now, as a dialog captures it when it opens.
Future<HistoryState> historyOf(RepoLocation repo) =>
    GitCliReadOperations().getHistory(repo);

/// What an interactive rebase onto [onto] starts from now.
Future<RebaseStart> startFrom(RepoLocation repo, String onto) async =>
    RebaseStart(
      history: await historyOf(repo),
      onto: CommitSha(onto),
      commits: [
        for (final line in (await git(repo.path, [
          'rev-list',
          '--reverse',
          '$onto..HEAD',
        ])).split('\n'))
          if (line.isNotEmpty) CommitSha(line),
      ],
    );
