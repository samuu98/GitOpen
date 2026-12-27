import 'package:equatable/equatable.dart';

import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';

final class RepoStatus extends Equatable {
  const RepoStatus({
    required this.isDetached,
    required this.isBare,
    required this.entries,
    this.untrackedFolders = const {},
    this.currentBranch,
    this.headSha,
    this.ahead = 0,
    this.behind = 0,
    this.upstream,
    this.isUpstreamGone = false,
  });
  final String? currentBranch;
  final CommitSha? headSha;
  final bool isDetached;
  final bool isBare;
  final List<WorkingFileEntry> entries;

  /// Files behind the folder names Git abbreviates in status.
  final Map<String, List<String>> untrackedFolders;

  /// A staged deletion and its untracked replacement share one path.
  int get changedFileCount => {
    for (final entry in entries) ...?untrackedFolders[entry.path],
    for (final entry in entries)
      if (!untrackedFolders.containsKey(entry.path)) entry.path,
  }.length;

  bool get hasConflicts => entries.any(
    (entry) => entry.workingTreeState == WorkingFileState.conflicted,
  );

  /// Ahead/behind of the current branch vs its upstream.  Parsed from the
  /// `# branch.ab +N -M` line in `git status --porcelain=v2 --branch`.
  /// Both default to 0 when the branch has no upstream.
  final int ahead;
  final int behind;

  /// The remote branch the current one follows, such as "origin/main".
  final String? upstream;

  /// The branch follows [upstream], which is no longer there.
  final bool isUpstreamGone;

  @override
  List<Object?> get props => [
    currentBranch,
    headSha,
    isDetached,
    isBare,
    entries,
    untrackedFolders,
    ahead,
    behind,
    upstream,
    isUpstreamGone,
  ];
}
