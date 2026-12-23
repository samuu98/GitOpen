import 'dart:io';

import 'package:gitopen/application/git/repo_overview_reader.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

class GitCliRepoOverviewReader implements RepoOverviewReader {
  GitCliRepoOverviewReader({GitProcessRunner? runner})
    : _runner = runner ?? GitProcessRunner();

  final GitProcessRunner _runner;

  @override
  Future<int> countCommits(
    RepoLocation repo, {
    required List<String> refs,
  }) async {
    // Through stdin: thousands of refs do not fit a Windows command line.
    final out = refs.isEmpty
        ? await _runner.run(repo.path, [
            'rev-list',
            '--count',
            // The refs the app keeps for itself are not in History.
            '--exclude=refs/gitopen/*',
            '--all',
          ])
        : await _runner.runWithStdin(
            repo.path,
            ['rev-list', '--count', '--stdin'],
            '${refs.join('\n')}\n',
          );
    return int.parse(out.trim());
  }

  @override
  Future<DateTime?> lastFetch(RepoLocation repo) async {
    final dirs = await _gitDirs(repo);
    FileStat? newest;
    for (final dir in {dirs.own, dirs.common}) {
      final stat = FileStat.statSync(p.join(dir, 'FETCH_HEAD'));
      if (stat.type != FileSystemEntityType.file) continue;
      if (newest == null || stat.modified.isAfter(newest.modified)) {
        newest = stat;
      }
    }
    // Git empties the file when a fetch starts and fills it when it ends.
    return newest == null || newest.size == 0 ? null : newest.modified;
  }

  @override
  Future<OperationStep?> operationStep(RepoLocation repo) async {
    final gitDir = (await _gitDirs(repo)).own;
    for (final (dir, current, total) in const [
      ('rebase-merge', 'msgnum', 'end'),
      ('rebase-apply', 'next', 'last'),
    ]) {
      final step = _number(p.join(gitDir, dir, current));
      final steps = _number(p.join(gitDir, dir, total));
      if (step != null && steps != null) return (current: step, total: steps);
    }
    return null;
  }

  static int? _number(String path) {
    try {
      return int.tryParse(File(path).readAsStringSync().trim());
    } on FileSystemException {
      return null;
    }
  }

  /// The directory of this worktree and the one all worktrees share.
  Future<({String own, String common})> _gitDirs(RepoLocation repo) async {
    final out = await _runner.run(repo.path, [
      'rev-parse',
      '--git-dir',
      '--git-common-dir',
    ]);
    final dirs = [
      for (final line in out.trim().split('\n'))
        p.normalize(p.join(repo.path, line.trim())),
    ];
    return (own: dirs.first, common: dirs.last);
  }
}
