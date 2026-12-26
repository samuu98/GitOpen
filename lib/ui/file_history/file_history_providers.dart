import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

typedef FileHistoryKey = ({
  RepoLocation repo,
  String path,
  CommitSha? at,
  String? committedPath,
});

/// The versions of a file, read again when the branch moves. Leaving stops git.
final fileHistoryProvider = FutureProvider.family
    .autoDispose<FileHistory, FileHistoryKey>((ref, key) {
      ref
        ..watch(gitReadOperationsProvider)
        ..watch(
          localBranchesProvider(key.repo).select(
            (branches) => branches.value
                ?.firstWhereOrNull((branch) => branch.isCurrent)
                ?.tipSha,
          ),
        );
      final left = Completer<void>();
      ref.onDispose(left.complete);
      return ref
          .watch(fileHistoryReaderProvider)
          .versions(
            key.repo,
            key.path,
            at: key.at,
            committedPath: key.committedPath,
            cancel: left.future,
          );
    });

/// Versions gone past in less than this start no git of their own.
const _pause = Duration(milliseconds: 120);

/// Who wrote each line of a version (`git blame --porcelain`).
final fileBlameProvider = FutureProvider.family
    .autoDispose<List<BlameLine>, ({RepoLocation repo, FileVersion version})>(
      (ref, key) async {
        final git = ref.watch(gitReadOperationsProvider);
        await Future<void>.delayed(_pause);
        if (!ref.mounted) return const [];
        return git.getBlame(key.repo, key.version.path, at: key.version.sha);
      },
    );

typedef FileComparisonKey = ({
  RepoLocation repo,
  FileVersion version,

  /// Of the file on disk.
  String path,
});

/// From a version to the file on disk, with no difference when they are equal.
final fileComparisonProvider = FutureProvider.family
    .autoDispose<({bool onDisk, FileDiff? diff}), FileComparisonKey>((
      ref,
      key,
    ) async {
      final left = Completer<void>();
      ref.onDispose(left.complete);
      final reader = ref.watch(fileHistoryReaderProvider);
      await Future<void>.delayed(_pause);
      if (!ref.mounted) return (onDisk: false, diff: null);
      // Read again when the working copy is.
      await ref.watch(repoStatusProvider(key.repo).future);
      if (!ref.mounted) return (onDisk: false, diff: null);
      final now = await reader.onDisk(key.repo, key.path);
      if (!ref.mounted || !now.exists) return (onDisk: false, diff: null);
      return (
        onDisk: true,
        diff: await reader.compareWithDisk(
          key.repo,
          key.version,
          key.path,
          cancel: left.future,
        ),
      );
    });
