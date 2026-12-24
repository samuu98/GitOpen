import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The restore points of a repository, newest first. A failure waits for the
/// user's Retry instead of being tried again in the background.
final restorePointListProvider = FutureProvider.autoDispose
    .family<List<RestorePoint>, RepoLocation>(
      (ref, repo) async =>
          switch (await ref.watch(restorePointsProvider).list(repo)) {
            GitSuccess(:final value) => value,
            GitFailure(:final kind, :final message) => throw GitReadException(
              kind,
              message,
            ),
          },
      retry: (_, _) => null,
    );
