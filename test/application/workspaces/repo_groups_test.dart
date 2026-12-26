import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/workspaces/repo_groups.dart';
import 'package:gitopen/application/workspaces/repo_tree_node.dart';
import 'package:gitopen/domain/repositories/folder.dart';
import 'package:gitopen/domain/repositories/folder_id.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

void main() {
  RepoNode repo(String name) =>
      RepoNode(RepoLocation(RepoId(name), '/$name', name), 0);
  FolderNode folder(String name, List<RepoTreeNode> children) => FolderNode(
    Folder(
      id: FolderId(name),
      name: name,
      parentId: null,
      sortOrder: 0,
      collapsed: true,
    ),
    children,
  );

  test('groups by folder, the ones in none first', () {
    final groups = groupsOf([
      folder('Work', [
        folder('Clients', [repo('atlas')]),
        repo('kelvin'),
        folder('Empty', []),
      ]),
      repo('notes'),
    ]);
    expect(
      [
        for (final group in groups)
          (group.name, group.repos.map((repo) => repo.displayName).join(' ')),
      ],
      [(null, 'notes'), ('Work', 'kelvin'), ('Work / Clients', 'atlas')],
    );
    expect(groupsOf([]), isEmpty);
  });
}
