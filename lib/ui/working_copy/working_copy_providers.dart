import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';

final workingCopyStatusProvider = FutureProvider.family
    .autoDispose<List<WorkingFileEntry>, RepoLocation>(
      (ref, repo) async {
        final status = await ref.watch(repoStatusProvider(repo).future);
        return status.entries;
      },
    );

/// The file the keys are on in Changes, for the actions elsewhere in the app
/// that are about one file.
final selectedFileProvider =
    StateProvider.family<({String path, bool staged})?, RepoLocation>(
      (_, _) => null,
    );

/// That file with its entry of the status, while it is still changed. Git names
/// a new folder, not the files in it.
final selectedChangeProvider = Provider.autoDispose
    .family<({String path, WorkingFileEntry entry})?, RepoLocation>((
      ref,
      repo,
    ) {
      final path = ref.watch(selectedFileProvider(repo))?.path;
      if (path == null) return null;
      final entries = ref.watch(workingCopyStatusProvider(repo)).value;
      for (final entry in entries ?? const <WorkingFileEntry>[]) {
        if (entry.path == path ||
            entry.path.endsWith('/') && path.startsWith(entry.path)) {
          return (path: path, entry: entry);
        }
      }
      return null;
    });

/// Files shown whole whatever their length, by repository and path.
final shownInFullProvider = StateProvider.autoDispose
    .family<Set<String>, RepoLocation>(
      (_, _) => const {},
    );
