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

final class WorkingFileEntry extends Equatable {

  const WorkingFileEntry({
    required this.path,
    required this.indexState,
    required this.workingTreeState,
    this.oldPath,
    this.unmerged,
    this.isSubmodule = false,
  });
  final String path;
  final WorkingFileState indexState;
  final WorkingFileState workingTreeState;
  final String? oldPath;

  /// Set when the path is in conflict.
  final UnmergedKind? unmerged;

  /// Whether a side of the conflict is a submodule.
  final bool isSubmodule;

  @override
  List<Object?> get props => [
    path,
    indexState,
    workingTreeState,
    oldPath,
    unmerged,
    isSubmodule,
  ];
}
