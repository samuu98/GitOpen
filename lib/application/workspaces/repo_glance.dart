import 'dart:async';

import 'package:gitopen/application/git/repo_overview_reader.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/workspaces/bounded_queue.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// What one repository says at a glance.
sealed class RepoGlance {
  const RepoGlance(this.repo);
  final RepoLocation repo;

  /// Whether something in it waits for the user.
  bool get needsAttention;
}

final class RepoSeen extends RepoGlance {
  const RepoSeen(
    super.repo, {
    this.branch,
    this.headSha,
    this.isDetached = false,
    this.upstream,
    this.isUpstreamGone = false,
    this.changed = 0,
    this.ahead = 0,
    this.behind = 0,
    this.lastFetch,
    this.hasRemote,
    this.operation = InProgressOp.none,
    this.step,
  });

  /// Null while HEAD is detached.
  final String? branch;

  /// Null before the first commit.
  final CommitSha? headSha;
  final bool isDetached;
  final String? upstream;
  final bool isUpstreamGone;

  /// Files changed.
  final int changed;
  final int ahead;
  final int behind;

  /// Null when there was none, or when the newest one failed.
  final DateTime? lastFetch;

  /// Null if not checked.
  final bool? hasRemote;
  final InProgressOp operation;
  final OperationStep? step;

  @override
  bool get needsAttention =>
      changed > 0 || ahead > 0 || behind > 0 || operation != InProgressOp.none;
}

/// Why a repository cannot be read.
enum RepoTrouble {
  /// The folder is not there.
  missing,
  notARepository,

  /// It has no working files.
  bare,
  denied,

  /// Git refuses a folder that belongs to another user.
  notTrusted,

  /// Git did not answer in time.
  slow,
  other,
}

final class RepoUnreadable extends RepoGlance {
  const RepoUnreadable(super.repo, this.trouble, this.detail);
  final RepoTrouble trouble;

  /// What git or the system said.
  final String detail;

  @override
  bool get needsAttention => true;
}

/// Reads one repository without locking it and without writing in it.
abstract interface class RepoGlanceReader {
  /// Never fails: what goes wrong is a [RepoUnreadable]. The read stops when
  /// [cancel] completes.
  Future<RepoGlance> read(RepoLocation repo, {Future<void>? cancel});

  /// Whether [repo] has somewhere to fetch from.
  Future<bool> hasRemote(RepoLocation repo);
}

/// Reads many repositories, few at a time over all its calls.
final class ReadRepositories {
  ReadRepositories(this._reader);

  final RepoGlanceReader _reader;
  final BoundedQueue _queue = BoundedQueue(4);

  /// One glance for each of [repos], as each answers. Cancelling the
  /// subscription stops the reads still running and drops the others.
  Stream<RepoGlance> call(List<RepoLocation> repos) {
    final stopped = Completer<void>();
    final glances = StreamController<RepoGlance>();
    var left = repos.length;

    Future<void> read(RepoLocation repo) async {
      if (stopped.isCompleted) return;
      final glance = await Future.any([
        _reader.read(repo, cancel: stopped.future),
        stopped.future.then((_) => null),
      ]);
      if (stopped.isCompleted) return;
      glances.add(glance!);
      if (--left == 0) await glances.close();
    }

    glances
      ..onListen = () {
        if (repos.isEmpty) unawaited(glances.close());
        for (final repo in repos) {
          _queue.add(() => read(repo));
        }
      }
      ..onCancel = () {
        if (!stopped.isCompleted) stopped.complete();
      };
    return glances.stream;
  }
}
