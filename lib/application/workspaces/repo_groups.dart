import 'package:gitopen/application/workspaces/repo_tree_node.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Repositories shown under one heading, or under none.
typedef RepoGroup = ({String? name, List<RepoLocation> repos});

/// The repositories of the tree by folder: the ones in no folder first, then
/// each folder that holds some, called "Work / Clients" inside another.
List<RepoGroup> groupsOf(List<RepoTreeNode> tree, [String? name]) {
  final here = [
    for (final node in tree)
      if (node is RepoNode) node.location,
  ];
  return [
    if (here.isNotEmpty) (name: name, repos: here),
    for (final node in tree)
      if (node is FolderNode)
        ...groupsOf(
          node.children,
          name == null ? node.folder.name : '$name / ${node.folder.name}',
        ),
  ];
}
