import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_revision.dart';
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

/// Every changed file with its lines, in the order of their paths.
final changesProvider = FutureProvider.autoDispose
    .family<List<SheetFile>, RepoLocation>((ref, repo) async {
      final git = ref.watch(gitReadOperationsProvider);
      final readWhole = ref.read(workingCopyPatchReaderProvider);
      final inFull = ref.watch(shownInFullProvider(repo));
      final listed = await ref.watch(workingCopyStatusProvider(repo).future);
      if (listed.isEmpty) return const [];
      const specs = (
        staged: DiffSpecIndexVsHead(),
        rest: DiffSpecWorkingTreeVsIndex(),
      );
      final (staged, rest) = await (
        git.getDiff(repo, specs.staged),
        git.getDiff(repo, specs.rest),
      ).wait;
      final stagedOf = {for (final file in staged.files) file.path: file};
      final restOf = {for (final file in rest.files) file.path: file};
      final byPath = <String, List<WorkingFileEntry>>{};
      final folders = <String, int>{};
      for (final entry in listed) {
        if (!entry.path.endsWith('/')) {
          byPath.putIfAbsent(entry.path, () => []).add(entry);
          continue;
        }
        final inside = await ref.read(untrackedFilesReaderProvider)(
          repo,
          entry.path,
        );
        final asOne = inside.length > _filesOfAFolder;
        if (asOne) folders[entry.path] = inside.length;
        for (final path in asOne ? [entry.path] : inside) {
          byPath
              .putIfAbsent(path, () => [])
              .add(
                WorkingFileEntry(
                  path: path,
                  indexState: entry.indexState,
                  workingTreeState: entry.workingTreeState,
                ),
              );
        }
      }

      Future<FileDiff?> whole(FileDiff? file, DiffSpec spec) async {
        if (file == null || !file.truncated) return file;
        final lines = file.linesAdded + file.linesDeleted;
        if (lines > _linesShown && !inFull.contains(file.path)) return file;
        final result = await git.getDiffForFile(repo, spec, file.path);
        return result.files.firstOrNull ?? file;
      }

      Future<SheetFile> read(String path) async {
        final entries = byPath[path]!;
        final index = stagedOf[path];
        final work = restOf[path];
        if (index == null &&
            work == null &&
            entries.single.workingTreeState == WorkingFileState.untracked) {
          if (path.endsWith('/')) {
            return untrackedFolder(entries.single, folders[path] ?? 1);
          }
          final content = await git.getFileBytes(
            repo,
            const FileRevisionWorkingTree(),
            path,
            maxBytes: _untrackedBytes,
          );
          return untrackedFile(
            entries.single,
            content.bytes,
            content.sizeBytes,
          );
        }
        if (index != null &&
            work != null &&
            !index.isBinary &&
            !work.isBinary) {
          final (a, b) = await (
            readWhole(repo, path, staged: true),
            readWhole(repo, path, staged: false),
          ).wait;
          if (a != null && b != null) {
            return composeFile(
              path: path,
              entries: entries,
              staged: a,
              unstaged: b,
              areWhole: true,
            );
          }
        }
        return composeFile(
          path: path,
          entries: entries,
          staged: await whole(index, specs.staged),
          unstaged: await whole(work, specs.rest),
        );
      }

      final paths = byPath.keys.toList()..sort();
      final files = <SheetFile>[];
      for (final some in paths.slices(_readTogether)) {
        files.addAll(await some.map(read).wait);
      }
      return files;
    });

/// Changed lines of a file shown without asking.
const _linesShown = 20000;
const _untrackedBytes = 1024 * 1024;
const _readTogether = 16;

/// An untracked folder with more files than these is shown as one.
const _filesOfAFolder = 1000;
