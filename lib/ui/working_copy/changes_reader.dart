import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/diff_cap.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// Every changed file in the order of their paths, as soon as the status is
/// known; the lines of a file come when it is asked for with [Changes.want].
final changesProvider = AsyncNotifierProvider.autoDispose
    .family<Changes, List<SheetFile>, RepoLocation>(Changes.new);

/// The parts of the view that show the lines of the files.
enum ChangesPart { sheet, commit }

/// Files read with one command, and those commands at a time.
const _readTogether = 16;
const _readsAtOnce = 2;

/// Windows takes no longer command than about 32,000 characters.
const _pathsTogether = 12000;

/// Changed lines of a file shown without asking.
const _linesShown = 20000;
const _untrackedBytes = 1024 * 1024;

/// An untracked folder with more files than these is shown as one.
const _filesOfAFolder = 1000;

class _Read {
  _Read(this.paths);
  final List<String> paths;
  final Completer<void> stop = Completer();
  late final Future<void> done;
}

class Changes extends AsyncNotifier<List<SheetFile>> {
  Changes(this.repo);

  final RepoLocation repo;

  /// The paths each part of the view shows, those on screen first.
  final Map<Object, List<String>> _wanted = {
    for (final part in ChangesPart.values) part: const [],
  };
  bool _asked = false;

  /// Those who can wait for more files to read together.
  final Set<Object> _patient = {};
  Map<String, SheetFile> _files = const {};

  /// What the last status said of each file.
  Map<String, List<WorkingFileEntry>> _entries = const {};

  /// Files shown as they were before the last refresh, until read again.
  final Set<String> _old = {};

  /// How many files are in an untracked folder shown as one.
  Map<String, int> _folders = const {};
  Map<String, ChangeCount> _counts = const {};
  final Set<_Read> _reads = {};
  Completer<void>? _counting;
  bool _counted = false;

  /// What was read before a refresh no longer holds after it.
  int _round = 0;

  Iterable<String> get _inOrder => _wanted.values.flattened;

  bool _isMissing(String path) => switch (_files[path]) {
    null => false,
    final file => !file.isRead || _old.contains(path),
  };

  @override
  Future<List<SheetFile>> build() async {
    final round = ++_round;
    ref
      ..onDispose(_stopReads)
      ..watch(gitReadOperationsProvider)
      ..watch(shownInFullProvider(repo));
    final listed = await ref.watch(workingCopyStatusProvider(repo).future);
    final folders = <String, List<String>>{
      for (final entry in listed)
        if (entry.path.endsWith('/')) entry.path: [],
    };
    if (folders.isNotEmpty) {
      final inside = await ref.read(untrackedFilesReaderProvider)(
        repo,
        folders.keys.toList(),
      );
      for (final path in inside) {
        for (
          var end = path.indexOf('/');
          end >= 0;
          end = path.indexOf('/', end + 1)
        ) {
          if (folders[path.substring(0, end + 1)] case final files?) {
            files.add(path);
            break;
          }
        }
      }
    }
    if (!ref.mounted || round != _round) return const [];
    // What was asked meanwhile was asked of the list as it was.
    _stopReads();
    _round++;

    final byPath = <String, List<WorkingFileEntry>>{};
    for (final entry in listed) {
      final inside = folders[entry.path];
      for (final path
          in inside == null || inside.length > _filesOfAFolder
              ? [entry.path]
              : inside) {
        byPath
            .putIfAbsent(path, () => [])
            .add(
              inside == null
                  ? entry
                  : WorkingFileEntry(
                      path: path,
                      indexState: entry.indexState,
                      workingTreeState: entry.workingTreeState,
                    ),
            );
      }
    }
    _entries = byPath;
    _folders = folders.map((path, files) => MapEntry(path, files.length));
    final shown = _inOrder.toSet();
    final before = _files;
    _files = {
      for (final path in byPath.keys.toList()..sort()) path: _listed(path),
    };
    _old.clear();
    for (final path in shown) {
      final file = before[path];
      if (file == null || !file.isRead || (_files[path]?.isRead ?? true)) {
        continue;
      }
      _files[path] = file;
      _old.add(path);
    }
    _counted = false;
    _pump();
    return _files.values.toList();
  }

  SheetFile _listed(String path) {
    final file = SheetFile.listed(
      path: path,
      entries: _entries[path]!,
      counted: _counts[path],
    );
    return file.isConflicted ? conflictedFile(path, file.entries) : file;
  }

  void _stopReads() {
    for (final read in _reads) {
      if (!read.stop.isCompleted) read.stop.complete();
    }
    _reads.clear();
    if (_counting case final counting? when !counting.isCompleted) {
      counting.complete();
    }
    _counting = null;
  }

  void _show() => state = AsyncData(_files.values.toList());

  /// Reads the files at [paths] in this order, instead of those [who] asked
  /// for before; those not read yet wait for more to come unless it is [now].
  void want(Object who, List<String> paths, {bool now = true}) {
    if (!ref.mounted) return;
    _asked = true;
    now ? _patient.remove(who) : _patient.add(who);
    if (!listEquals(_wanted[who], paths)) {
      _wanted[who] = paths;
      _forgetUnwanted();
    }
    _pump();
  }

  void _forgetUnwanted() {
    final wanted = _inOrder.toSet();
    final gone = _old.where((path) => !wanted.contains(path)).toList();
    if (gone.isNotEmpty) {
      // What they were is not what they are, and nobody asks any more.
      _old.removeAll(gone);
      for (final path in gone) {
        _files[path] = _listed(path);
      }
      _show();
    }
    for (final read in _reads.toList()) {
      if (!read.paths.any(wanted.contains)) {
        read.stop.complete();
        _reads.remove(read);
      }
    }
  }

  /// The file at [path] with its lines, or null when it is not changed.
  Future<SheetFile?> read(String path) async {
    await future;
    final who = Object();
    want(who, [path]);
    while (ref.mounted && _isMissing(path) && _reads.isNotEmpty) {
      await Future.any(_reads.map((read) => read.done));
    }
    _wanted.remove(who);
    return _files[path];
  }

  /// Ends when what is on screen is as git has it now.
  Future<void> caughtUp() async {
    await future;
    while (ref.mounted && _old.isNotEmpty && _reads.isNotEmpty) {
      await Future.any(_reads.map((read) => read.done));
    }
  }

  void _pump() {
    final isUrgent =
        _old.isNotEmpty ||
        _wanted.entries.any(
          (part) => !_patient.contains(part.key) && part.value.any(_isMissing),
        );
    while (isUrgent && _reads.length < _readsAtOnce) {
      final reading = {for (final read in _reads) ...read.paths};
      final next = <String>{};
      var length = 0;
      for (final path in _inOrder) {
        if (!_isMissing(path) || reading.contains(path)) continue;
        length += path.length;
        if (next.isNotEmpty && length > _pathsTogether) break;
        next.add(path);
        if (next.length == _readTogether) break;
      }
      if (next.isEmpty) break;
      final read = _Read(next.toList());
      _reads.add(read);
      read.done = _run(read, _round);
    }
    if (_reads.isEmpty && _asked) unawaited(_count(_round));
  }

  Future<void> _run(_Read read, int round) async {
    bool isOver() => !ref.mounted || round != _round || !_reads.contains(read);
    final found = <SheetFile>[];
    Future<void> add(List<String> paths) async {
      try {
        found.addAll(await _readFiles(paths, read.stop.future));
      } on Object catch (error) {
        if (isOver()) return;
        if (paths.length == 1) return found.add(_unread(paths.single, error));
        // One of them must not hide the others.
        for (final path in paths) {
          await add([path]);
        }
      }
    }

    await add(read.paths);
    if (isOver()) return;
    _reads.remove(read);
    for (final file in found) {
      if (!_files.containsKey(file.path)) continue;
      _files[file.path] = file;
      _old.remove(file.path);
    }
    _show();
    _pump();
  }

  SheetFile _unread(String path, Object error) {
    var cause = error;
    while (cause is ParallelWaitError) {
      cause = switch (cause.errors) {
        (final AsyncError<dynamic>? a, final AsyncError<dynamic>? b) =>
          (a ?? b)!.error,
        final List<AsyncError<dynamic>?> all => all.nonNulls.first.error,
        final other => other as Object,
      };
    }
    return SheetFile(
      path: path,
      entries: _entries[path]!,
      note:
          'Could not be read: '
          '${cause is GitReadException ? cause.message : cause}',
    );
  }

  Future<List<SheetFile>> _readFiles(
    List<String> paths,
    Future<void> stop,
  ) async {
    final diffs = ref.read(fileDiffsReaderProvider);
    final git = ref.read(gitReadOperationsProvider);
    final readWhole = ref.read(workingCopyPatchReaderProvider);
    final inFull = ref.read(shownInFullProvider(repo));
    final entries = {
      for (final path in paths) path: _entries[path]!,
    };
    Iterable<WorkingFileEntry> having(
      bool Function(WorkingFileEntry entry) test,
    ) => entries.values.flattened.where(test);
    Future<Map<String, FileDiff>> read(
      Iterable<WorkingFileEntry> some, {
      required bool staged,
    }) async {
      if (some.isEmpty) return const {};
      final files = await diffs(
        repo,
        staged: staged,
        paths: {
          for (final entry in some) ...[?entry.oldPath, entry.path],
        }.toList(),
        cancel: stop,
      );
      return {for (final file in files) file.path: file};
    }

    final (staged, unstaged) = await (
      read(
        having(
          (e) =>
              e.indexState != WorkingFileState.unmodified &&
              e.indexState != WorkingFileState.untracked,
        ),
        staged: true,
      ),
      read(
        having(
          (e) =>
              e.workingTreeState != WorkingFileState.unmodified &&
              e.workingTreeState != WorkingFileState.untracked,
        ),
        staged: false,
      ),
    ).wait;

    FileDiff? shown(FileDiff? file) =>
        file == null ||
            file.linesAdded + file.linesDeleted <= _linesShown ||
            inFull.contains(file.path)
        ? file
        : capDiffResult(DiffResult(files: [file])).files.single;

    Future<SheetFile> one(String path) async {
      final index = staged[path];
      final work = unstaged[path];
      final own = entries[path]!;
      if (index == null &&
          work == null &&
          own.length == 1 &&
          own.single.workingTreeState == WorkingFileState.untracked) {
        if (path.endsWith('/')) {
          return untrackedFolder(own.single, _folders[path] ?? 1);
        }
        final content = await git.getFileBytes(
          repo,
          const FileRevisionWorkingTree(),
          path,
          maxBytes: _untrackedBytes,
        );
        return untrackedFile(own.single, content.bytes, content.sizeBytes);
      }
      if (index != null && work != null && !index.isBinary && !work.isBinary) {
        final (a, b) = await (
          readWhole(repo, path, staged: true),
          readWhole(repo, path, staged: false),
        ).wait;
        if (a != null && b != null) {
          return composeFile(
            path: path,
            entries: own,
            staged: a,
            unstaged: b,
            areWhole: true,
          );
        }
      }
      return composeFile(
        path: path,
        entries: own,
        staged: shown(index),
        unstaged: shown(work),
      );
    }

    return paths.map(one).wait;
  }

  /// Counts the lines of the files nobody looked at yet.
  Future<void> _count(int round) async {
    if (_counted || _files.values.every((file) => file.isRead)) return;
    _counted = true;
    final stop = _counting = Completer();
    final read = ref.read(changeCountReaderProvider);
    final Map<String, int> staged;
    final Map<String, int> unstaged;
    try {
      (staged, unstaged) = await (
        read(repo, staged: true, cancel: stop.future),
        read(repo, staged: false, cancel: stop.future),
      ).wait;
    } on Object {
      return; // The files are shown without a count.
    }
    if (!ref.mounted || round != _round) return;
    _counts = {
      for (final path in {...staged.keys, ...unstaged.keys})
        path: (staged: staged[path] ?? 0, unstaged: unstaged[path] ?? 0),
    };
    for (final MapEntry(key: path, value: file) in _files.entries.toList()) {
      if (file.isRead) continue;
      _files[path] = _listed(path);
    }
    _show();
  }
}
