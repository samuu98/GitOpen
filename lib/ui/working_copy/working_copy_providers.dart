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
    StateProvider.autoDispose<({String path, bool staged})?>((_) => null);

/// Files shown whole whatever their length, by repository and path.
final shownInFullProvider = StateProvider.autoDispose
    .family<Set<String>, RepoLocation>(
      (_, _) => const {},
    );
