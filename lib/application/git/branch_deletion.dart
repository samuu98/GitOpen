import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/refs/branch.dart';

/// The deletable sides for a branch the user asked to delete.
class BranchDeletionTargets {
  const BranchDeletionTargets({
    this.localName,
    this.localIsCurrent = false,
    this.remoteRef,
  });

  /// Local branch short name (e.g. "feature"), or null when there is none.
  final String? localName;

  /// True when the local side is the checked-out branch (cannot be deleted).
  final bool localIsCurrent;

  /// Remote ref as `<remote>/<branch>` (e.g. "origin/feature"), or null.
  final String? remoteRef;
}

const _remotePrefix = 'refs/remotes/';

/// Whether the tracking ref [ref] of one of [remotes] and the local branch
/// [local] have the same name: a branch that only tracks another one is not its
/// server side.
bool _sameName(String ref, String local, Iterable<String> remotes) {
  if (!ref.startsWith(_remotePrefix)) return false;
  final name = ref.substring(_remotePrefix.length);
  final remote = remoteNameForBranch(name, remotes);
  return remote != null && name == '$remote/$local';
}

/// Maps the right-clicked [clicked] branch (plus the full [all] branch list)
/// to its local and remote deletion targets, given the names of the [remotes].
BranchDeletionTargets branchDeletionTargets(
  Branch clicked,
  List<Branch> all,
  Iterable<String> remotes,
) {
  if (!clicked.isRemote) {
    final up = clicked.upstreamFullName;
    final remoteRef = up != null && _sameName(up, clicked.name, remotes)
        ? up.substring(_remotePrefix.length)
        : null;
    return BranchDeletionTargets(
      localName: clicked.name,
      localIsCurrent: clicked.isCurrent,
      remoteRef: remoteRef,
    );
  }
  // Clicked a remote branch: find the local branch tracking it.
  Branch? trackingLocal;
  for (final b in all) {
    if (!b.isRemote &&
        b.upstreamFullName == clicked.fullName &&
        _sameName(clicked.fullName, b.name, remotes)) {
      trackingLocal = b;
      break;
    }
  }
  return BranchDeletionTargets(
    remoteRef: clicked.name,
    localName: trackingLocal?.name,
    localIsCurrent: trackingLocal?.isCurrent ?? false,
  );
}
