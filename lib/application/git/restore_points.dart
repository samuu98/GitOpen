import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Which paths an action can overwrite or remove, in the index or on disk.
enum RestoreScope {
  /// No path.
  none,

  /// The paths the action names, and nothing else.
  listed,

  /// The named paths and every tracked path that differs from HEAD.
  changed,

  /// The same, and every untracked file.
  everything,
}

/// What an action can overwrite, move or remove. A restore point saves exactly
/// this, and restoring writes nothing else.
final class RestoreWriteSet {
  const RestoreWriteSet({
    this.head = false,
    this.headOnRefs = false,
    this.index = RestoreScope.none,
    this.files = RestoreScope.none,
    this.paths = const [],
    this.target,
    this.stash,
    this.stashList = false,
    this.refs = const {},
    this.settings = const {},
    this.rebase = false,
    this.worktrees = const [],
    this.serverBranches = const {},
    this.losesNothing = false,
    this.bytes = false,
  });

  /// `git reset --<mode>` to [to].
  factory RestoreWriteSet.reset(
    CommitSha to,
    ResetMode mode,
  ) => RestoreWriteSet(
    head: true,
    index: mode == ResetMode.soft ? RestoreScope.none : RestoreScope.changed,
    files: mode == ResetMode.hard ? RestoreScope.changed : RestoreScope.none,
    target: to.value,
  );

  /// Discarding or deleting the files at [paths].
  const RestoreWriteSet.files(List<String> paths)
    : this(files: RestoreScope.listed, paths: paths);

  /// Removing a stash without touching the files.
  const RestoreWriteSet.stashDrop() : this(stashList: true);

  /// Applying or popping [stash]. With [overLocal], the local changes are
  /// stashed away first, so every one of them can be lost.
  RestoreWriteSet.stashApply(CommitSha stash, {bool overLocal = false})
    : this(
        index: overLocal ? RestoreScope.changed : RestoreScope.listed,
        files: overLocal ? RestoreScope.everything : RestoreScope.listed,
        stash: stash.value,
        stashList: true,
      );

  /// Moving a part of the file at [path] into a new stash.
  RestoreWriteSet.partialStash(String path)
    : this(files: RestoreScope.listed, paths: [path], stashList: true);

  /// HEAD, the branch it is on, and a merge, cherry-pick or revert under way.
  final bool head;

  /// [head], but only when it is on one of [refs].
  final bool headOnRefs;
  final RestoreScope index;
  final RestoreScope files;

  /// Paths relative to the repository root; a folder stands for its files.
  final List<String> paths;

  /// Commit the action moves to: the paths it changes count as [paths].
  final String? target;

  /// Stash the action applies: the paths it changes count as [paths].
  final String? stash;

  /// Whether the action adds or removes stashes.
  final bool stashList;

  /// Full names of the branches and tracking refs it moves or removes.
  final Set<String> refs;

  /// Full names of the branches whose settings it changes, but not where they
  /// are.
  final Set<String> settings;

  /// A rebase with the settings of the user: with `rebase.updateRefs` git also
  /// moves the branches on the commits it replays.
  final bool rebase;

  /// Folders of the linked worktrees it removes.
  final List<String> worktrees;

  /// Branches it removes on a server, `<remote>/<branch>` to commit. Their
  /// commits must be present locally.
  final Map<String, String> serverBranches;

  /// The point is only there to undo the action, so it can be saved after it,
  /// together with what the action left.
  final bool losesNothing;

  /// Whether to save the bytes of the files git reports as clean as well. Git
  /// can write them again with other line endings.
  final bool bytes;

  RestoreWriteSet _losingNothing() => RestoreWriteSet(
    head: head,
    headOnRefs: headOnRefs,
    index: index,
    files: files,
    paths: paths,
    target: target,
    stash: stash,
    stashList: stashList,
    refs: refs,
    settings: settings,
    rebase: rebase,
    worktrees: worktrees,
    serverBranches: serverBranches,
    losesNothing: true,
    bytes: bytes,
  );
}

/// Result of [RestorePoints.capture]: the new point, or the untracked files
/// that are too large to be covered, for the caller to confirm.
final class RestoreCapture {
  const RestoreCapture.saved(String this.id) : uncovered = const [];
  const RestoreCapture.refused(this.uncovered) : id = null;

  final String? id;
  final List<String> uncovered;
}

/// One saved point, newest first in [RestorePoints.list].
final class RestorePoint {
  const RestorePoint({
    required this.id,
    required this.action,
    required this.createdAt,
    required this.complete,
    this.serverBranches = const {},
  });

  final String id;

  /// The action it was taken for, as shown to the user.
  final String action;
  final DateTime createdAt;

  /// False when the app stopped before the action finished: the point can only
  /// be brought back to a new place, with [RestorePoints.recover].
  final bool complete;

  /// Branches the action removed on a server. Putting one back is a separate
  /// push, never part of [RestorePoints.restore].
  final Map<String, String> serverBranches;
}

/// What undoing an action means, for the questions asked before.
final class UndoPlan {
  const UndoPlan({
    required this.action,
    this.serverBranches = const {},
    this.message,
    this.sentTo,
    this.replaced,
    this.revertable,
  });

  final String action;

  /// Branches the action removed on a server, with their commits.
  final Map<String, String> serverBranches;

  /// Message of the commit the action made, or took back.
  final String? message;

  /// The branch of a server that got the outcome of the action since, such as
  /// `origin/main`.
  final String? sentTo;

  /// The commit [sentTo] was at when the action was a push that replaced it.
  final CommitSha? replaced;

  /// The one commit the action added, which a new commit can take back.
  final CommitSha? revertable;
}

/// Where [RestorePoints.recover] put the data.
final class RecoveredData {
  const RecoveredData({required this.branches, this.folder, this.stashes = 0});

  final List<String> branches;
  final String? folder;
  final int stashes;
}

/// Saves what an action can lose before it runs, and puts it back.
///
/// Not covered: ignored files, what is inside submodules, untracked nested
/// repositories, and the untracked files the caller accepted as too large.
/// Files git reports as clean are written again by git, not saved, unless
/// [RestoreWriteSet.bytes] asks for them.
abstract interface class RestorePoints {
  /// Saves everything in [writes]. When untracked files are too large to save
  /// and not all of them are in [acceptUncovered], nothing is saved and they
  /// are returned.
  Future<GitResult<RestoreCapture>> capture(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes, {
    List<String> acceptUncovered = const [],
  });

  /// Records that the action is about to do [step], or has done it.
  Future<void> log(
    RepoLocation repo,
    String id,
    String step, {
    required bool done,
  });

  /// Records the state the action left, whether it succeeded or not. Never
  /// throws: a point without that state can still be recovered. When the action
  /// stopped at a conflict, the point stays open: see [waiting].
  Future<void> complete(RepoLocation repo, String id);

  /// The point of the start of the operation that waits for the person in the
  /// worktree of [repo], or null.
  Future<RestorePoint?> waiting(RepoLocation repo);

  /// Completes the point that waited, once the last conflict of a stash is
  /// solved or, when the app has just [stepped] in the operation of the point
  /// [waiting] gave, that ended. Never throws.
  Future<void> settle(RepoLocation repo, {bool stepped = false});

  /// Writes the bytes saved in point [id] back in the files that have the
  /// same content for git, such as with other line endings, and in those the
  /// action deleted on its way. Called before [complete]; never throws.
  Future<void> keepBytes(RepoLocation repo, String id);

  /// [complete] and [restore] in one, for an action that failed: afterwards
  /// it leaves nothing to undo.
  Future<GitResult<void>> takeBack(RepoLocation repo, String id);

  Future<GitResult<List<RestorePoint>>> list(RepoLocation repo);

  /// What undoing the action of point [id] would mean now.
  Future<GitResult<UndoPlan>> plan(RepoLocation repo, String id);

  /// Undoes the action of point [id] and returns the point that undoes this.
  /// Refuses, naming what changed, when anything the action wrote is no longer
  /// as it left it.
  Future<GitResult<String>> restore(RepoLocation repo, String id);

  /// Copies the data of point [id] to new branches, a new stash, and the new
  /// [folder], without touching the current state.
  Future<GitResult<RecoveredData>> recover(
    RepoLocation repo,
    String id,
    String folder,
  );

  /// Removes the points saved before [before].
  Future<GitResult<void>> prune(RepoLocation repo, {required DateTime before});
}

/// How long a point is kept.
const restorePointLifetime = Duration(days: 30);

extension ProtectedAction on RestorePoints {
  /// Runs [write] behind a restore point. When the point cannot be saved, or
  /// [confirmUncovered] does not accept the files it leaves out, [write] never
  /// starts.
  Future<GitResult<T>> protect<T>(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes,
    Future<GitResult<T>> Function() write, {
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    final saved = await captureConfirmed(
      repo,
      action,
      writes,
      confirmUncovered: confirmUncovered,
    );
    switch (saved) {
      case GitFailure(:final kind, :final message, :final rawOutput):
        return GitFailure(kind, message, rawOutput);
      case GitSuccess(value: final id):
        try {
          return await write();
        } finally {
          await complete(repo, id);
        }
    }
  }

  /// Runs [write], which loses nothing, behind a restore point when one can be
  /// saved whole, and without it otherwise.
  Future<T> offerUndo<T>(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes,
    Future<T> Function() write,
  ) async {
    final id = switch (await capture(repo, action, writes._losingNothing())) {
      GitSuccess(value: RestoreCapture(:final id)) => id,
      GitFailure() => null,
    };
    try {
      return await write();
    } finally {
      if (id != null) await complete(repo, id);
    }
  }

  /// [capture], asking [confirmUncovered] about the files left out.
  Future<GitResult<String>> captureConfirmed(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes, {
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    var accepted = const <String>[];
    while (true) {
      final result = await capture(
        repo,
        action,
        writes,
        acceptUncovered: accepted,
      );
      switch (result) {
        case GitFailure(:final kind, :final message, :final rawOutput):
          return GitFailure(
            kind,
            'Nothing was changed, because no restore point could be saved: '
            '$message',
            rawOutput,
          );
        case GitSuccess(value: RestoreCapture(:final id?)):
          return GitSuccess(id);
        case GitSuccess(value: RestoreCapture(:final uncovered)):
          if (confirmUncovered == null || !await confirmUncovered(uncovered)) {
            return GitFailure(
              GitErrorKind.other,
              'Nothing was changed. A restore point cannot hold: '
              '${uncovered.join(', ')}',
            );
          }
          accepted = uncovered;
      }
    }
  }
}
