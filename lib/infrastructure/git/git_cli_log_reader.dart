import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/commits/gpg_signature_status.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';

/// The base NUL-separated `git log` fields shared by [GitCliLogReader]'s
/// commit readers, in order: sha, parents, author name/email/date, committer
/// name/email/date, subject, co-author trailers. The rest of the body (%b) is
/// intentionally omitted — for big repos it dominates the log output and is
/// fetched on demand instead (see [GitCliLogReader.getCommitFullMessage]).
const String _baseCommitFormat =
    '%H%x00%P%x00%an%x00%ae%x00%aI%x00%cn%x00%ce%x00%cI%x00%s'
    '%x00%(trailers:key=Co-authored-by,unfold)';
const int _baseCommitFieldCount = 10;

/// Builds the `git log --format` string for one commit record.
///
/// When [verifySignature] is true, `%G?` (GPG status) is appended as a final
/// field. `%G?` makes git **verify** every commit's signature, which costs
/// seconds on a history with signed commits whose public keys are not present
/// locally — so callers that never display the status (the commit graph,
/// file history) leave it off and the log returns promptly.
String commitLogFormat({required bool verifySignature}) =>
    verifySignature ? '$_baseCommitFormat%x00%G?' : _baseCommitFormat;

/// The number of NUL-separated fields [commitLogFormat] emits per commit.
int commitLogFieldCount({required bool verifySignature}) =>
    verifySignature ? _baseCommitFieldCount + 1 : _baseCommitFieldCount;

/// Reads commit history (`git log`) for the read-operations facade: the
/// streaming graph log, per-file history, and on-demand full messages.
/// Moved verbatim from `GitCliReadOperations`.
final class GitCliLogReader {
  GitCliLogReader(this._runner);
  final GitProcessRunner _runner;

  /// The commits as git finds them. A generator notices a cancel only at its
  /// next commit, which a search can take long to find: git is ended at once.
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) {
    final stop = Completer<void>();
    late final StreamSubscription<CommitInfo> read;
    late final StreamController<CommitInfo> commits;
    commits = StreamController(
      onListen: () => read = _read(repo, query, stop).listen(
        commits.add,
        onError: commits.addError,
        onDone: commits.close,
      ),
      onPause: () => read.pause(),
      onResume: () => read.resume(),
      onCancel: () {
        stop.complete();
        return read.cancel();
      },
    );
    return commits.stream;
  }

  Stream<CommitInfo> _read(
    RepoLocation repo,
    CommitQuery query,
    Completer<void> stop,
  ) async* {
    final after = query.after;
    final before = query.before;
    if (before != null && before.millisecondsSinceEpoch <= 0) return;
    if (after == null || after.millisecondsSinceEpoch <= 0) {
      yield* _log(repo, query, stop);
      return;
    }
    var started = false;
    try {
      await for (final commit in _log(repo, query, stop, since: after)) {
        started = true;
        yield commit;
      }
    } on GitProcessException catch (error) {
      // Git 2.30–2.36 cannot filter without pruning the walk. Page only
      // after filtering, so an older child cannot hide a newer parent.
      if (started || !error.stderr.contains('--since-as-filter')) rethrow;
      if (stop.isCompleted) return;
      var matches = _log(repo, query, stop, page: false)
          .where((commit) => !commit.committer.when.isBefore(after))
          .skip(query.skip ?? 0);
      if (query.take case final take?) matches = matches.take(take);
      yield* matches;
    }
  }

  Stream<CommitInfo> _log(
    RepoLocation repo,
    CommitQuery query,
    Completer<void> stop, {
    DateTime? since,
    bool page = true,
  }) async* {
    // NOTE: format intentionally omits the commit body (%b).  For very large
    // repos the body dominates `git log` output (multi-paragraph merges,
    // generated changelogs, etc.) and was causing the graph load to blow up
    // memory.  The graph only ever displays the subject line; full message
    // is fetched on demand via [getCommitFullMessage] when a commit row is
    // selected.  GPG status (%G?) is included only when the caller asks
    // ([CommitQuery.verifySignature]) because verifying every commit is
    // multi-second on signed histories; each commit produces exactly
    // [fieldCount] NUL-separated fields.
    final fieldCount = commitLogFieldCount(
      verifySignature: query.verifySignature,
    );
    final args = <String>[
      'log',
      '-z',
      '--encoding=UTF-8',
      '--topo-order',
      '--date-order',
      '--format=${commitLogFormat(verifySignature: query.verifySignature)}',
    ];
    if (page && query.skip != null) args.add('--skip=${query.skip}');
    if (page && query.take != null) args.add('--max-count=${query.take}');
    if (since != null) {
      args.add('--since-as-filter=@${since.millisecondsSinceEpoch ~/ 1000}');
    }
    if (query.before case final before?) {
      // Git includes the second passed to --until.
      args.add('--until=@${before.millisecondsSinceEpoch ~/ 1000 - 1}');
    }

    // Search filters.  Appended only when set so that an empty query produces
    // byte-identical args to the pre-search behaviour.  When BOTH grep and
    // author are present, --all-match makes git require every --grep/--author
    // condition to hold (git's default is to OR them).
    final grep = query.grep;
    if (grep != null) {
      args
        ..add('--grep=$grep')
        ..add('--regexp-ignore-case');
    }
    final author = query.author;
    if (author != null) {
      args.add('--author=$author');
    }
    if (grep != null && author != null) {
      args.add('--all-match');
    }
    final touchingContent = query.touchingContent;
    if (touchingContent != null) {
      args.add('-S$touchingContent');
    }

    final refs = query.refs;
    if (refs != null && refs.isNotEmpty) {
      final invalidRef = RegExp(r'^-|[\r\n\x00\uFFFD]');
      if (refs.any((ref) => ref.isEmpty || invalidRef.hasMatch(ref))) {
        throw GitProcessException(args, -1, 'Invalid Git log reference');
      }
      args.add('--stdin');
    } else if (query.refSpec != null) {
      args.addAll(['--end-of-options', query.refSpec!, '--']);
    } else {
      // Without explicit refs, include all commits reachable from any ref so
      // that commits only referenced by tags (not by a branch HEAD) still
      // appear in the graph and their tag decorations show correctly. The refs
      // that hold the restore points are the app's own.
      args.addAll(['--exclude=refs/gitopen/*', '--all']);
    }

    // Stream the output instead of buffering the whole stdout via
    // [Process.run].  On big repos this avoids holding the full log
    // payload in memory, and — more importantly for debugging — emits
    // periodic progress log lines so a hang shows up at a specific
    // commit count instead of as silent dead air.  If the caller cancels
    // or throws while iterating, the [try/finally] makes sure the spawned
    // git process is killed so we don't leak a wedged subprocess.
    const tag = 'log -z --topo-order';
    final sw = Stopwatch()..start();
    appLog.d('git[$tag] start (streaming)');

    final proc = await _runner.start(repo.path, args);
    unawaited(stop.future.then((_) => _runner.end(proc)));
    final stderr = proc.stderr.transform(gitOutputDecoder).join();
    final input = refs == null || refs.isEmpty
        ? Future<IOException?>.value()
        : writeGitInput(proc, utf8.encode('${refs.join('\n')}\n'));

    final pending = Queue<String>();
    var remainder = '';
    var emitted = 0;
    var completedNormally = false;

    try {
      await for (final chunk in proc.stdout.transform(gitOutputDecoder)) {
        final combined = remainder + chunk;
        final parts = combined.split('\x00');
        // Last part is the unterminated tail (or empty if the chunk ended
        // exactly on a NUL).  Everything before it is a complete field.
        remainder = parts.removeLast();
        pending.addAll(parts);

        while (pending.length >= fieldCount) {
          final f = List<String>.generate(
            fieldCount,
            (_) => pending.removeFirst(),
          );
          yield _parseCommitFields(f);
          emitted++;
          if (emitted % 500 == 0) {
            appLog.d(
              'git[$tag] streamed $emitted commits '
              '(${sw.elapsedMilliseconds}ms)',
            );
          }
        }
      }

      if (stop.isCompleted) return;

      // Flush the trailing partial field (only non-empty if git didn't
      // terminate its last record with a NUL — defensive, shouldn't happen
      // with -z) and emit any final complete record.
      if (remainder.isNotEmpty) pending.add(remainder);
      while (pending.length >= fieldCount) {
        final f = List<String>.generate(
          fieldCount,
          (_) => pending.removeFirst(),
        );
        yield _parseCommitFields(f);
        emitted++;
      }

      final exit = await proc.exitCode;
      final err = await stderr;
      final inputError = await input;
      appLog.d(
        'git[$tag] done in ${sw.elapsedMilliseconds}ms '
        '(exit=$exit, commits=$emitted)',
      );
      completedNormally = true;

      if (exit != 0) {
        // Empty repo: 'fatal: your current branch ... does not have any
        // commits yet' or 'unknown revision'. Treat both as empty.
        if (err.contains('does not have any commits yet') ||
            err.contains('bad default revision') ||
            err.contains('unknown revision')) {
          return;
        }
        throw GitProcessException(args, exit, err);
      }
      if (inputError != null) {
        throw GitProcessException(
          args,
          -1,
          'Could not send Git log refs: $inputError',
        );
      }
    } finally {
      if (!completedNormally) {
        // Caller bailed out (timeout, cancel, error) — terminate the
        // subprocess so we don't leak a wedged git.exe.
        unawaited(_runner.end(proc));
        unawaited(stderr.catchError((_) => ''));
        unawaited(input.then<void>((_) {}, onError: (Object _) {}));
      }
    }
  }

  CommitInfo _parseCommitFields(List<String> f) {
    final summary = f[8];
    final coAuthors = f[9].trimRight();
    return CommitInfo(
      sha: CommitSha(f[0]),
      parentShas: f[1].isEmpty
          ? const []
          : f[1].split(' ').map(CommitSha.new).toList(),
      author: CommitSignature(f[2], f[3], DateTime.parse(f[4])),
      committer: CommitSignature(f[5], f[6], DateTime.parse(f[7])),
      summary: summary,
      // The rest of the body is fetched on demand via getCommitFullMessage.
      message: coAuthors.isEmpty ? summary : '$summary\n\n$coAuthors',
      // The %G? field is present only when signature verification was
      // requested (see [commitLogFormat]); absent → treat as unsigned.
      signatureStatus: f.length > _baseCommitFieldCount
          ? GpgSignatureStatus.fromGitCode(f[_baseCommitFieldCount])
          : GpgSignatureStatus.unsigned,
    );
  }

  Future<String?> getCommitFullMessage(
    RepoLocation repo,
    CommitSha sha,
  ) async {
    try {
      return await readEditableCommitMessage(_runner, repo, sha);
    } on GitProcessException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Symmetric divergence counts between two commits:
  /// `git rev-list --left-right --count a...b` → (left: only reachable from
  /// [a], right: only reachable from [b]).
  Future<({int left, int right})> countDivergence(
    RepoLocation repo,
    CommitSha a,
    CommitSha b,
  ) async {
    final out = await _runner.run(repo.path, [
      'rev-list',
      '--left-right',
      '--count',
      '${a.value}...${b.value}',
    ]);
    final parts = out.trim().split(RegExp(r'\s+'));
    return (left: int.parse(parts[0]), right: int.parse(parts[1]));
  }
}

Future<String> readEditableCommitMessage(
  GitProcessRunner runner,
  RepoLocation repo,
  CommitSha sha,
) async {
  final bytes = await runner.runBytes(repo.path, [
    'log',
    '-1',
    '--encoding=UTF-8',
    '--format=%B',
    '--end-of-options',
    sha.value,
    '--',
  ]);
  return utf8.decode(bytes).trimRight();
}
