import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/launcher/io_repo_folder_scanner.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('gitopen_scan_');
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test('returns immediate subdirs with a .git directory or file, sorted',
      () async {
    // a/.git (directory) — a normal clone.
    Directory(p.join(root.path, 'a', '.git')).createSync(recursive: true);
    // c/.git (file) — a worktree/submodule.
    Directory(p.join(root.path, 'c')).createSync();
    File(p.join(root.path, 'c', '.git')).writeAsStringSync('gitdir: ../x');
    // b — a plain folder, not a repo.
    Directory(p.join(root.path, 'b')).createSync();
    // loose.txt — a file, not a directory.
    File(p.join(root.path, 'loose.txt')).writeAsStringSync('x');

    final repos =
        await const IoRepoFolderScanner().findRepositories(root.path);

    expect(repos, [p.join(root.path, 'a'), p.join(root.path, 'c')]);
  });

  test('returns empty for a non-existent parent', () async {
    final missing = p.join(root.path, 'nope');
    expect(
      await const IoRepoFolderScanner().findRepositories(missing),
      isEmpty,
    );
  });

  test('finds repos nested under intermediate non-repo folders', () async {
    // The reported case: repos grouped one level down under container folders.
    // root/Personal/GitOpen/.git  and  root/Novomatic/svc/.git
    Directory(p.join(root.path, 'Personal', 'GitOpen', '.git'))
        .createSync(recursive: true);
    Directory(p.join(root.path, 'Novomatic', 'svc', '.git'))
        .createSync(recursive: true);

    final repos =
        await const IoRepoFolderScanner().findRepositories(root.path);

    expect(repos, [
      p.join(root.path, 'Novomatic', 'svc'),
      p.join(root.path, 'Personal', 'GitOpen'),
    ]);
  });

  test('does not descend into a repo (ignores nested .git / submodules)',
      () async {
    Directory(p.join(root.path, 'repo', '.git')).createSync(recursive: true);
    // A submodule with its own .git nested inside the repo must NOT surface.
    Directory(p.join(root.path, 'repo', 'sub', '.git'))
        .createSync(recursive: true);

    final repos =
        await const IoRepoFolderScanner().findRepositories(root.path);

    expect(repos, [p.join(root.path, 'repo')]);
  });

  test('stops when told to, with what it has', () async {
    for (final name in ['a', 'b', 'c']) {
      Directory(p.join(root.path, name, '.git')).createSync(recursive: true);
    }
    var asked = 0;
    final repos = await const IoRepoFolderScanner().findRepositories(
      root.path,
      isStopped: () => ++asked > 1,
    );
    expect(repos, hasLength(1));
  });

  test('reports the current folder and each repository found', () async {
    final folder = p.join(root.path, 'clients');
    final repo = p.join(folder, 'station');
    Directory(p.join(repo, '.git')).createSync(recursive: true);
    final visits = <(int, String)>[];
    await const IoRepoFolderScanner().findRepositories(
      root.path,
      onProgress: (count, path) => visits.add((count, path)),
    );
    expect(visits, [(0, root.path), (0, folder), (1, repo)]);
  });

  test('skips bare repositories regardless of their name', () async {
    for (final name in ['mirror', 'ordinary.git']) {
      final path = p.join(root.path, name);
      Directory(p.join(path, 'objects', 'da', '.git'))
          .createSync(recursive: true);
      Directory(p.join(path, 'refs')).createSync();
      if (name == 'mirror') File(p.join(path, 'HEAD')).createSync();
    }
    final visited = <String>[];
    final repos = await const IoRepoFolderScanner().findRepositories(
      root.path,
      onProgress: (_, path) => visited.add(path),
    );
    expect(repos, [p.join(root.path, 'ordinary.git', 'objects', 'da')]);
    final bare = p.join(root.path, 'mirror');
    expect(visited.where((path) => p.isWithin(bare, path)), isEmpty);
    expect(
      await const IoRepoFolderScanner().findRepositories(bare),
      isEmpty,
    );
  });

  test('skips hidden directories and node_modules', () async {
    Directory(p.join(root.path, '.hidden', 'r', '.git'))
        .createSync(recursive: true);
    Directory(p.join(root.path, 'node_modules', 'pkg', '.git'))
        .createSync(recursive: true);
    Directory(p.join(root.path, 'visible', '.git'))
        .createSync(recursive: true);

    final repos =
        await const IoRepoFolderScanner().findRepositories(root.path);

    expect(repos, [p.join(root.path, 'visible')]);
  });
}
