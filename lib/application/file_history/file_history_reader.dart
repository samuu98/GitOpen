import 'package:equatable/equatable.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// What a version is made of, from the mode git records for it.
enum FileVersionKind { file, executable, symlink, submodule }

/// The file as one commit left it.
final class FileVersion extends Equatable {
  const FileVersion({
    required this.sha,
    required this.path,
    required this.change,
    required this.summary,
    required this.authorName,
    required this.authorEmail,
    required this.when,
    this.blob,
    this.parentBlob,
    this.kind = FileVersionKind.file,
    this.previousPath,
  });

  final CommitSha sha;

  /// The name the file had in this version.
  final String path;

  /// The name before, in a version that changed it.
  final String? previousPath;
  final FileChangeKind change;

  /// The object that holds the content, or null when the commit removed the
  /// file.
  final String? blob;

  /// The old object in Git's raw diff, from parent one for a merge.
  final String? parentBlob;
  final FileVersionKind kind;

  final String summary;
  final String authorName;
  final String authorEmail;
  final DateTime when;

  @override
  List<Object?> get props => [
    sha,
    path,
    previousPath,
    change,
    blob,
    parentBlob,
    kind,
    summary,
    authorName,
    authorEmail,
    when,
  ];
}

/// How a history answers for the commit it was asked at.
enum FileHistoryStart {
  /// It begins at the version of that commit, or no commit was asked for.
  asked,

  /// The commit did not change the file: it begins at the version it has.
  unchanged,

  /// The version of the commit is not among those found: it begins at the
  /// newest one.
  missing,
}

/// Every version of a file, oldest first.
final class FileHistory {
  const FileHistory({
    required this.path,
    required this.versions,
    this.start = 0,
    this.startsAt = FileHistoryStart.asked,
  });

  /// The name the file has now, which a rename may have changed since the
  /// history was asked for.
  final String path;
  final List<FileVersion> versions;

  /// Index of the version to begin at.
  final int start;
  final FileHistoryStart startsAt;
}

/// The file on disk, as git sees it right now.
final class FileOnDisk extends Equatable {
  const FileOnDisk({
    required this.exists,
    this.changed = false,
    this.untracked = false,
    this.unprotected = false,
  });

  final bool exists;

  /// It holds changes that are in no commit.
  final bool changed;

  /// Git does not follow it at all.
  final bool untracked;

  /// Git was told to ignore it or its changes, so no restore point keeps them.
  final bool unprotected;

  @override
  List<Object?> get props => [exists, changed, untracked, unprotected];
}

/// The history of single files. Every read leaves the repository as it is.
abstract interface class FileHistoryReader {
  /// The versions of the file at [path], across renames, among the commits of
  /// HEAD and of [at]. It begins at the version [at] has, or at the newest one.
  /// [committedPath] is the last committed name of a file renamed since.
  /// Git is stopped when [cancel] completes, and the read then fails.
  Future<FileHistory> versions(
    RepoLocation repo,
    String path, {
    CommitSha? at,
    String? committedPath,
    Future<void>? cancel,
  });

  /// The difference from [version] to the file on disk at [path], or null when
  /// they are the same.
  Future<FileDiff?> compareWithDisk(
    RepoLocation repo,
    FileVersion version,
    String path, {
    Future<void>? cancel,
  });

  Future<FileOnDisk> onDisk(RepoLocation repo, String path);

  /// Opens the contents of [repo] for many small reads.
  BlobReader openBlobs(RepoLocation repo);
}

/// Reads the contents of one repository, one at a time.
abstract interface class BlobReader {
  /// The content of [blob]; without its bytes when it has more than
  /// [maxBytes].
  Future<FileContent> read(String blob, {required int maxBytes});

  /// Stops the read under way, which then fails.
  void stop();

  void close();
}
