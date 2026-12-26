import 'package:equatable/equatable.dart';

enum WorkingFileState {
  unmodified,
  added,
  modified,
  deleted,
  renamed,
  conflicted,
  untracked,
  ignored,
}

/// What each side of a conflict did to a path, by git's own two letters.
enum UnmergedKind {
  bothModified('UU'),
  bothAdded('AA'),
  bothDeleted('DD'),
  deletedByUs('DU'),
  deletedByThem('UD'),
  addedByUs('AU'),
  addedByThem('UA');

  const UnmergedKind(this.code);
  final String code;

  static UnmergedKind? of(String code) =>
      values.where((kind) => kind.code == code).firstOrNull;

  /// Whether both sides have a file at the path.
  bool get hasBothSides => this == bothModified || this == bothAdded;
}

/// What a side of a conflict has at a path: git's mode and object. The mode is
/// all zeros when it has nothing.
typedef ConflictStage = ({String mode, String id});

final class WorkingFileEntry extends Equatable {
  const WorkingFileEntry({
    required this.path,
    required this.indexState,
    required this.workingTreeState,
    this.oldPath,
    this.unmerged,
    this.isSubmodule = false,
    this.submoduleCommitOnly = false,
    this.stages,
  });
  final String path;
  final WorkingFileState indexState;
  final WorkingFileState workingTreeState;
  final String? oldPath;

  /// Set when the path is in conflict.
  final UnmergedKind? unmerged;

  /// Whether the index, working tree or a side of a conflict is a submodule.
  final bool isSubmodule;

  /// The submodule is at another commit with no local changes of its own.
  final bool submoduleCommitOnly;

  /// What the two sides of the conflict have.
  final ({ConflictStage ours, ConflictStage theirs})? stages;

  @override
  List<Object?> get props => [
    path,
    indexState,
    workingTreeState,
    oldPath,
    unmerged,
    isSubmodule,
    submoduleCommitOnly,
    stages,
  ];
}
