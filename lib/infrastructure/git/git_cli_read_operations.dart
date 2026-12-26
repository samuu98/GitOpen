import 'dart:io';
import 'dart:typed_data';

import 'package:gitopen/application/diff/diff_cap.dart';
import 'package:gitopen/application/git/bisect_state.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/reflog_entry.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/infrastructure/git/git_cli_bisect.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_log_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_writer.dart';
import 'package:gitopen/infrastructure/git/git_cli_status_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';

/// Thin facade over the per-concern CLI readers.
///
/// Owns nothing but the wiring: one [GitProcessRunner] shared by a
/// [GitCliStatusReader] (status), [GitCliLogReader] (commit history),
/// [GitCliRefReader] (branches/tags/remotes/stashes/submodules) and
/// [GitCliFileReader] (diff/tree/blame/working file).  Every interface method
/// is a one-line delegation, so behaviour lives in exactly one collaborator —
/// plus the error boundary: transport failures ([GitProcessException], file
/// system errors) are rethrown as the application-typed [GitReadException].
final class GitCliReadOperations implements GitReadOperations {
  GitCliReadOperations({GitProcessRunner? runner}) {
    final r = runner ?? GitProcessRunner();
    _classifier = GitResultRunner(r);
    _status = GitCliStatusReader(r);
    _log = GitCliLogReader(r);
    _refs = GitCliRefReader(r);
    _files = GitCliFileReader(r);
    _bisect = GitCliBisect(r);
  }

  late final GitResultRunner _classifier;
  late final GitCliStatusReader _status;
  late final GitCliLogReader _log;
  late final GitCliRefReader _refs;
  late final GitCliFileReader _files;
  late final GitCliBisect _bisect;

  @override
  Future<BisectState?> getBisectState(RepoLocation repo) =>
      _guard(() => _bisect.state(repo));

  /// Maps transport failures to the typed application error. Reads have no
  /// result-wrapper like writes' `GitResult`, so the boundary is exceptions:
  /// classified kind + git's stderr only (never the argv dump).
  Future<T> _guard<T>(Future<T> Function() op) async {
    try {
      return await op();
    } on GitProcessException catch (e) {
      throw GitReadException(_classifier.classify(e), e.stderr.trim());
    } on FileSystemException catch (e) {
      throw GitReadException(GitErrorKind.other, e.message);
    }
  }

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) =>
      _guard(() => _status.getStatus(repo));

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) {
    // `yield*` would forward the inner stream's errors straight to the
    // subscriber, bypassing a try/catch — map them at the stream level.
    return _log
        .getCommits(repo, query)
        .handleError(
          (Object e) => throw GitReadException(
            _classifier.classify(e as GitProcessException),
            e.stderr.trim(),
          ),
          test: (e) => e is GitProcessException,
        );
  }

  @override
  Future<String?> getDefaultBranch(RepoLocation repo, String remote) =>
      _guard(() async {
        final prefix = 'refs/remotes/$remote/';
        final head = await _classifier.runner.capture(repo.path, [
          'symbolic-ref',
          '-q',
          '${prefix}HEAD',
        ]);
        final name = (head.stdout as String).trim();
        return name.startsWith(prefix) ? name.substring(prefix.length) : null;
      });

  @override
  Future<HistoryState> getHistory(RepoLocation repo) =>
      _guard(() => readHistory(_classifier.runner, repo));

  @override
  Future<bool> canReplay(
    RepoLocation repo,
    CommitSha sha,
    HistoryState history,
  ) => _guard(() async {
    final head = history.head.value;
    final parents = await _classifier.runner.run(repo.path, [
      'rev-list',
      '--parents',
      '--max-count=1',
      sha.value,
    ]);
    if (parents.trim().split(' ').length != 2) return false;
    final merge = await _classifier.runner.run(repo.path, [
      'rev-list',
      '--merges',
      '--max-count=1',
      '${sha.value}^..$head',
      '--',
    ]);
    return merge.isEmpty &&
        await isAncestor(_classifier, repo, sha.value, head);
  });

  @override
  Future<({String upstream, int commits})?> countPublished(
    RepoLocation repo,
    CommitSha onto,
    HistoryState history,
  ) => _guard(() async {
    final branch = history.branch;
    if (branch == null) return null;
    final refs = await _classifier.runner.run(repo.path, [
      'for-each-ref',
      '--format=%(upstream)%00%(upstream:short)',
      branch,
    ]);
    final [upstream, name] = refs.trim().split('\x00');
    if (upstream.isEmpty || !await commitExists(repo, upstream)) return null;
    Future<int> count(List<String> without) async => int.parse(
      await _classifier.runner.run(repo.path, [
        'rev-list',
        '--count',
        '${onto.value}..${history.head.value}',
        ...without,
        '--',
      ]),
    );
    return (
      upstream: name,
      commits: await count(const []) - await count(['^$upstream']),
    );
  });

  @override
  Future<Set<String>> unpublishedTips(RepoLocation repo) => _guard(() async {
    final runner = _classifier.runner;
    if ((await runner.run(repo.path, [
          'rev-parse',
          '--is-shallow-repository',
        ])).trim() !=
        'false') {
      return <String>{};
    }
    // Without a server every branch is only here, and the mark says nothing.
    if ((await runner.run(repo.path, ['remote'])).trim().isEmpty) {
      return <String>{};
    }
    // One history walk for the drawer, retaining the decorated tips.
    final commits = await runner.run(repo.path, [
      'rev-list',
      '--simplify-by-decoration',
      '--branches',
      '--not',
      '--remotes',
      '--',
    ], timeout: const Duration(seconds: 3));
    return commits
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
  });

  @override
  Future<String?> publishedOn(RepoLocation repo, CommitSha sha) =>
      _guard(() async {
        final names = await _classifier.runner.run(repo.path, [
          'for-each-ref',
          '--contains=${sha.value}',
          '--format=%(if)%(symref)%(then)%(else)%(refname:lstrip=2)%(end)',
          'refs/remotes',
        ], timeout: const Duration(seconds: 3));
        return names
            .split('\n')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .firstOrNull;
      });

  @override
  Future<bool> commitExists(RepoLocation repo, String ref) => _guard(() async {
    if (invalidPaths([ref])) return false;
    final args = [
      'rev-parse',
      '--verify',
      '--quiet',
      '--end-of-options',
      '$ref^{commit}',
    ];
    final result = await _classifier.capture(repo.path, args);
    if (result.exitCode == 0) return true;
    if (result.exitCode == 1) return false;
    throw GitProcessException(args, result.exitCode, result.stderr as String);
  });

  @override
  Future<String?> getCommitFullMessage(RepoLocation repo, CommitSha sha) =>
      _guard(() => _log.getCommitFullMessage(repo, sha));

  @override
  Future<({int left, int right})> countDivergence(
    RepoLocation repo,
    CommitSha a,
    CommitSha b,
  ) => _guard(() => _log.countDivergence(repo, a, b));

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) =>
      _guard(() => _refs.getLocalBranches(repo));

  @override
  Future<Map<String, ({int ahead, int behind})>> localBranchDivergence(
    RepoLocation repo,
  ) => _guard(() => _refs.localBranchDivergence(repo));

  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) =>
      _guard(() => _refs.getRemoteBranches(repo));

  @override
  Future<List<Branch>> getBranches(RepoLocation repo) =>
      _guard(() => _refs.getBranches(repo));

  @override
  Future<List<Tag>> getTags(RepoLocation repo) =>
      _guard(() => _refs.getTags(repo));

  @override
  Future<List<Remote>> getRemotes(
    RepoLocation repo, {
    Future<List<Branch>>? branches,
  }) => _guard(() => _refs.getRemotes(repo, branches: branches));

  @override
  Future<List<Stash>> getStashes(RepoLocation repo) =>
      _guard(() => _refs.getStashes(repo));

  @override
  Future<DiffResult> getStashDiff(RepoLocation repo, CommitSha stash) =>
      _guard(() async => capDiffResult(await _files.getStashDiff(repo, stash)));

  @override
  Future<List<ReflogEntry>> getReflog(RepoLocation repo, {int limit = 100}) =>
      _guard(() => _refs.getReflog(repo, limit: limit));

  @override
  Future<List<Worktree>> getWorktrees(RepoLocation repo) =>
      _guard(() => _refs.getWorktrees(repo));

  @override
  Future<List<Submodule>> getSubmodules(RepoLocation repo) =>
      _guard(() => _refs.getSubmodules(repo));

  @override
  Future<DiffResult> getDiff(
    RepoLocation repo,
    DiffSpec spec, {
    bool ignoreWhitespace = false,
    Future<void>? cancel,
  }) => _guard(
    () async => capDiffResult(
      await _files.getDiff(
        repo,
        spec,
        ignoreWhitespace: ignoreWhitespace,
        cancel: cancel,
      ),
    ),
  );

  @override
  Future<List<FileDiff>> getCommitFiles(
    RepoLocation repo,
    CommitSha sha, {
    Future<void>? cancel,
  }) => _guard(() => _files.getCommitFiles(repo, sha, cancel: cancel));

  @override
  Future<DiffResult> getDiffForFile(
    RepoLocation repo,
    DiffSpec spec,
    String path, {
    bool ignoreWhitespace = false,
  }) => _guard(
    () => _files.getDiff(
      repo,
      spec,
      paths: [path],
      ignoreWhitespace: ignoreWhitespace,
    ),
  );

  @override
  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  }) => _guard(() => _files.getFileTree(repo, sha, path, recursive: recursive));

  @override
  Future<List<BlameLine>> getBlame(
    RepoLocation repo,
    String path, {
    CommitSha? at,
  }) => _guard(() => _files.getBlame(repo, path, at: at));

  @override
  Future<FileContent> getFileBytes(
    RepoLocation repo,
    FileRevision revision,
    String path, {
    int maxBytes = kFilePreviewMaxBytes,
  }) => _guard(
    () => _files.getFileBytes(repo, revision, path, maxBytes: maxBytes),
  );

  @override
  Future<Uint8List?> readWorkingFile(RepoLocation repo, String relativePath) =>
      _guard(() => _files.readWorkingFile(repo, relativePath));

  @override
  Future<Uint8List?> readConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  }) => _guard(() => _files.readConflictSide(repo, path, ours: ours));

  @override
  Future<StoppedOperation> getStoppedOperation(
    RepoLocation repo,
    InProgressOp op,
  ) => _guard(() => _status.getStoppedOperation(repo, op));

  @override
  Future<int> conflictMarkerSize(RepoLocation repo, String path) =>
      _guard(() => _files.conflictMarkerSize(repo, path));

  @override
  Future<Map<String, int?>> conflictMarkersLeft(
    RepoLocation repo,
    List<String> paths,
  ) => _guard(() => _files.conflictMarkersLeft(repo, paths));

  @override
  Future<bool> isConflictEdited(RepoLocation repo, String path) =>
      _guard(() => _files.isConflictEdited(repo, path));
}
