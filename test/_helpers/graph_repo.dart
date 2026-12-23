import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';

/// A throwaway repository with a long history, written with `fast-import`.
class GraphRepo {
  GraphRepo._(this.location);

  final RepoLocation location;
  String get path => location.path;

  /// [commits] commits, one minute apart, on a main line with [sides] side
  /// branches that are merged back again and again. With [sides] 0 it is one
  /// straight line.
  static Future<GraphRepo> create(int commits, {int sides = 4}) async {
    final dir = await Directory.systemTemp.createTemp('graph_repo_');
    final repo = GraphRepo._(RepoLocation(RepoId.newId(), dir.path, 'graph'));
    await repo.git(['init', '-q', '-b', 'main']);
    await repo.git(['config', 'user.name', 'Ada']);
    await repo.git(['config', 'user.email', 'ada@x.io']);
    await repo.git(['config', 'commit.gpgsign', 'false']);
    final script = StringBuffer();
    var main = 0;
    final open = <int>[];
    for (var i = 1; i <= commits; i++) {
      final int from;
      int? merged;
      if (open.length < sides && i > 1 && i % 5 == 0) {
        from = main;
        open.add(i);
      } else if (open.isNotEmpty && i % 7 == 0) {
        from = main;
        merged = open.removeAt(i % open.length);
        main = i;
      } else if (open.isNotEmpty && i.isOdd) {
        final side = i % open.length;
        from = open[side];
        open[side] = i;
      } else {
        from = main;
        main = i;
      }
      final who = 'Ada <ada@x.io> ${1700000000 + i * 60} +0000';
      script
        ..write('commit refs/heads/main\nmark :$i\n')
        ..write('author $who\ncommitter $who\ndata ${'c$i'.length}\nc$i\n');
      if (from > 0) script.write('from :$from\n');
      if (merged != null) script.write('merge :$merged\n');
      script.write('M 100644 inline f${i % 9}.txt\ndata 2\nx\n\n');
    }
    script.write('reset refs/heads/main\nfrom :$main\n\n');
    for (final (i, tip) in open.indexed) {
      script.write('reset refs/heads/side$i\nfrom :$tip\n\n');
    }
    final import = await Process.start('git', [
      'fast-import',
      '--quiet',
      '--force',
    ], workingDirectory: dir.path);
    final errors = import.stderr.transform(utf8.decoder).join();
    import.stdin.write(script);
    await import.stdin.close();
    await import.stdout.drain<void>();
    if (await import.exitCode != 0) throw StateError(await errors);
    await repo.git(['reset', '-q', '--hard']);
    return repo;
  }

  Future<String> git(List<String> args) async {
    final result = await Process.run('git', args, workingDirectory: path);
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
    }
    return (result.stdout as String).trim();
  }

  Future<String> commit(String message) async {
    await git(['commit', '-q', '--allow-empty', '-m', message]);
    return git(['rev-parse', 'HEAD']);
  }

  Future<void> dispose() async {
    try {
      await Directory(path).delete(recursive: true);
    } on Object {
      // Best effort: Windows may still hold a file.
    }
  }
}

/// The real reader, noting what History asks of `git log`.
class SpyRead implements GitReadOperations {
  final GitReadOperations _git = GitCliReadOperations();
  final List<CommitQuery> logs = [];

  /// Commits git handed over for each of [logs].
  final List<int> handed = [];

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) {
    logs.add(query);
    handed.add(0);
    final log = logs.length - 1;
    return _git.getCommits(repo, query).map((commit) {
      handed[log]++;
      return commit;
    });
  }

  @override
  Future<bool> commitExists(RepoLocation repo, String ref) =>
      _git.commitExists(repo, ref);

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) =>
      _git.getLocalBranches(repo);

  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) =>
      _git.getRemoteBranches(repo);

  @override
  Future<List<Tag>> getTags(RepoLocation repo) => _git.getTags(repo);

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) => _git.getStatus(repo);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
