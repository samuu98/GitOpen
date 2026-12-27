import 'dart:io';

import 'package:gitopen/application/launcher/repo_folder_scanner.dart';
import 'package:path/path.dart' as p;

/// Filesystem-backed [RepoFolderScanner]. Walks the chosen folder recursively
/// and reports every directory that is a git repository — one with a `.git`
/// entry (a directory for clones, a file for worktrees/submodules).
///
/// Recursion rules keep the walk cheap and the results meaningful:
///  - it does NOT descend into a directory once it is identified as a repo, so
///    submodules / nested working trees are not reported as separate repos;
///  - it skips hidden directories (names starting with `.`) and `node_modules`,
///    which never hold repos the user means to open and can be huge.
///
/// Recursion is why selecting a parent that only contains *grouping* folders
/// (e.g. `repos/Personal/<repo>`, `repos/Novomatic/<repo>`) still finds the
/// repos — the previous depth-1 scan returned nothing in that layout.
final class IoRepoFolderScanner implements RepoFolderScanner {
  const IoRepoFolderScanner();

  @override
  Future<List<String>> findRepositories(
    String parentPath, {
    bool Function()? isStopped,
    void Function(int found, String folder)? onProgress,
  }) async {
    final parent = Directory(parentPath);
    final repos = <String>[];
    await _scan(parent, repos, isStopped ?? () => false, onProgress);
    repos.sort();
    return repos;
  }

  Future<void> _scan(
    Directory dir,
    List<String> out,
    bool Function() isStopped,
    void Function(int found, String folder)? onProgress,
  ) async {
    if (onProgress != null && !isStopped()) onProgress(out.length, dir.path);
    final List<FileSystemEntity> entries;
    try {
      entries = await dir.list(followLinks: false).toList();
    } on FileSystemException {
      return; // unreadable (permissions, race) — skip this branch
    }
    // A bare repository has no working tree. Its name need not end in .git.
    bool hasDirectory(String name) => entries.whereType<Directory>().any(
      (entry) => p.basename(entry.path) == name,
    );
    if (entries.whereType<File>().any((e) => p.basename(e.path) == 'HEAD') &&
        hasDirectory('objects') &&
        hasDirectory('refs')) {
      return;
    }
    for (final entity in entries) {
      if (isStopped()) return;
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.') || name == 'node_modules') continue;
      final gitPath = p.join(entity.path, '.git');
      // A dead network folder must not hold the window.
      // ignore: avoid_slow_async_io
      final type = await FileSystemEntity.type(gitPath);
      if (type != FileSystemEntityType.notFound) {
        out.add(entity.path);
        if (onProgress != null && !isStopped()) {
          onProgress(out.length, entity.path);
        }
        continue; // a repo: don't descend into it (skip submodules etc.)
      }
      await _scan(entity, out, isStopped, onProgress);
    }
  }
}
