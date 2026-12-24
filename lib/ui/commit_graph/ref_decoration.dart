/// Pre-computed decoration for a single ref pill in the commit row.
///
/// When a local branch and one (or more) of its remote-tracking branches
/// resolve to the same commit, they are merged into a single decoration
/// with [syncedRemotes] listing the remote-side names. The pill widget
/// uses that to render the local name + a sync indicator + the remote
/// host(s) rather than two stacked pills.
class RefDecoration {
  const RefDecoration({
    required this.name,
    required this.isRemote,
    required this.isTag,
    required this.isCurrent,
    this.syncedRemotes = const [],
  });
  final String name;
  final bool isRemote;
  final bool isTag;
  final bool isCurrent;
  final List<String> syncedRemotes;

  bool get isSynced => syncedRemotes.isNotEmpty;

  /// Whether this is the local branch [name].
  bool isLocal(String name) => !isRemote && !isTag && this.name == name;
}

/// The order of the signs of a commit: the current branch, then the other
/// local ones, then tags, then the ones on the server.
int compareDecorations(RefDecoration a, RefDecoration b) {
  int rank(RefDecoration r) {
    if (r.isCurrent) return 0;
    if (!r.isRemote && !r.isTag) return 1;
    if (r.isTag) return 2;
    return 3;
  }

  final cmp = rank(a).compareTo(rank(b));
  return cmp != 0 ? cmp : a.name.compareTo(b.name);
}
