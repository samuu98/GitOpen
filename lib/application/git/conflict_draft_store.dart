import 'dart:typed_data';

import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// What a person has written so far for one file in conflict.
typedef KeptDraft = ({
  /// The file as it was read, which the places below are in.
  Uint8List source,

  /// What the file holds on disk, or null for no file.
  Uint8List? disk,
  int markerSize,
  int current,
  Map<int, Choice> choices,

  /// The lines typed in the place of a part of the file.
  Map<int, List<String>> typed,
});

/// Keeps the work on conflicts that is not saved in their files yet, for the
/// next start of the app.
abstract interface class ConflictDraftStore {
  /// The versions of the file at [path] that are in conflict now, and what
  /// was kept for this same conflict. Never throws.
  Future<({String? versions, KeptDraft? draft})> read(
    RepoLocation repo,
    String path,
  );

  /// Keeps [draft] for the conflict between [versions], or nothing when it is
  /// null. Never throws.
  Future<void> write(
    RepoLocation repo,
    String path,
    String versions,
    KeptDraft? draft,
  );

  /// Forgets what is kept for the worktree of [repo]. Never throws.
  Future<void> clear(RepoLocation repo);
}
