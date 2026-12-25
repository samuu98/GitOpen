import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

enum LostKind { branch, stash, commit, files }

/// Work no branch, tag, server branch or stash reaches any more, or files an
/// action changed or deleted.
final class LostWork {
  const LostWork({
    required this.kind,
    required this.title,
    required this.reason,
    required this.lostAt,
    this.sha,
    this.branch,
    this.author = '',
    this.message = '',
    this.commits = 1,
    this.files,
    this.point,
  });

  final LostKind kind;

  /// The name of the branch, the message of the stash, the subject of the
  /// commit or the action that changed the files.
  final String title;

  /// Why it is not in the repository, such as "Branch deleted".
  final String reason;

  /// When it was lost, or when it was made if nothing tells the former.
  final DateTime lostAt;

  /// Its last commit. Null for files, which only [point] has.
  final CommitSha? sha;

  /// The branch it was on, when known.
  final String? branch;
  final String author;

  /// Whole message of [sha].
  final String message;

  /// How many commits only [sha] still leads to.
  final int commits;

  /// The paths it changes. Null until they are read.
  final List<String>? files;

  /// The restore point that has the files.
  final String? point;

  LostWork withFiles(List<String> files) => LostWork(
    kind: kind,
    title: title,
    reason: reason,
    lostAt: lostAt,
    sha: sha,
    branch: branch,
    author: author,
    message: message,
    commits: commits,
    files: files,
    point: point,
  );
}

/// What was found so far, newest first. While `searching`, the slow look at
/// every object of the repository is still to end.
typedef LostWorkFound = ({List<LostWork> work, bool searching});

abstract interface class LostWorkOperations {
  /// Looks for lost work, first where it takes no time. Cancelling the
  /// subscription stops the rest of the search.
  Stream<LostWorkFound> find(RepoLocation repo);

  /// The local branches, which a new one cannot be called like.
  Future<Set<String>> branchNames(RepoLocation repo);

  /// Puts the lost stash [work] on top of the list.
  Future<GitResult<void>> storeStash(RepoLocation repo, LostWork work);

  /// Gives the branch [name], where [work] was brought back, the settings a
  /// restore point holds of it, unless it has some.
  Future<GitResult<void>> restoreSettings(
    RepoLocation repo,
    LostWork work,
    String name,
  );
}

/// [wanted], or the first of `wanted-2`, `wanted-3`… that git accepts next to
/// the branches [taken].
String freeBranchName(String wanted, Set<String> taken) {
  bool clashes(String name) => taken.any((other) {
    // Refs can be files of a disk that ignores the case.
    final a = name.toLowerCase();
    final b = other.toLowerCase();
    return a == b || a.startsWith('$b/') || b.startsWith('$a/');
  });
  if (!clashes(wanted)) return wanted;
  // Below a branch no number helps: `a/b` cannot be next to `a`.
  final base =
      taken.any(
        (other) => wanted.toLowerCase().startsWith('${other.toLowerCase()}/'),
      )
      ? wanted.replaceAll('/', '-')
      : wanted;
  if (base != wanted && !clashes(base)) return base;
  var number = 2;
  while (clashes('$base-$number')) {
    number++;
  }
  return '$base-$number';
}
