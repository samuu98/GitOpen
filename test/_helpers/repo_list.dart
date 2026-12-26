import 'dart:async';

import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/application/workspaces/repo_tree_node.dart';
import 'package:gitopen/application/workspaces/repo_tree_store.dart';
import 'package:gitopen/domain/repositories/folder.dart';
import 'package:gitopen/domain/repositories/folder_id.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

RepoLocation listedRepo(String name, {String folder = r'D:\work'}) =>
    RepoLocation(RepoId(name), '$folder\\$name', name);

/// A list of repositories by folder; '' is no folder.
class FakeRepoList implements RepoTreeStore {
  FakeRepoList(this.byFolder);

  final Map<String, List<RepoLocation>> byFolder;

  @override
  Future<List<Folder>> loadFolders() async => [
    for (final (index, name) in byFolder.keys.indexed)
      if (name.isNotEmpty)
        Folder(
          id: FolderId(name),
          name: name,
          parentId: null,
          sortOrder: index,
          collapsed: false,
        ),
  ];

  @override
  Future<List<PlacedRepo>> loadPlacedRepos() async => [
    for (final MapEntry(key: folder, value: repos) in byFolder.entries)
      for (final (index, repo) in repos.indexed)
        PlacedRepo(
          location: repo,
          parentId: folder.isEmpty ? null : FolderId(folder),
          sortOrder: index,
        ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// Answers with [glances], by name; a repository without one never answers.
class FakeGlanceReader implements RepoGlanceReader {
  FakeGlanceReader(this.glances);

  final Map<String, RepoGlance> glances;
  final List<String> asked = [];
  final List<String> stopped = [];

  @override
  Future<RepoGlance> read(RepoLocation repo, {Future<void>? cancel}) async {
    asked.add(repo.displayName);
    final glance = glances[repo.displayName];
    if (glance != null) return glance;
    await cancel;
    stopped.add(repo.displayName);
    return RepoUnreadable(repo, RepoTrouble.slow, '');
  }

  @override
  Future<bool> hasRemote(RepoLocation repo) async => true;
}
