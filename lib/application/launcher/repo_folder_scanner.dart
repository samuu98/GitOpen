/// Discovers git repositories inside a parent folder so the UI can open a whole
/// folder of repos at once.
// ignore: one_member_abstracts
abstract interface class RepoFolderScanner {
  /// Absolute paths of the git repositories in [parentPath] and its folders,
  /// sorted by path. Empty when the parent is missing or has none. Once
  /// [isStopped] says so, those found until then.
  Future<List<String>> findRepositories(
    String parentPath, {
    bool Function()? isStopped,
    void Function(int found, String folder)? onProgress,
  });
}
