import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';

/// What was asked of the index and git has not confirmed yet.
@immutable
class StagingState {
  const StagingState({this.held, this.asked = const {}});

  /// The files as they were at the first of these requests. They stay on
  /// screen until git has caught up, so no line moves under the pointer.
  final List<SheetFile>? held;
  final Map<String, ({bool? whole, Map<SheetLine, bool> lines})> asked;

  bool isTaken(SheetFile file, SheetLine line) {
    final asked = this.asked[file.path];
    return asked?.lines[line] ?? asked?.whole ?? line.taken;
  }

  int takenLines(SheetFile file) {
    final asked = this.asked[file.path];
    if (asked == null) return file.takenLines;
    if (file.isRead) {
      return file.changes.where((line) => isTaken(file, line)).length;
    }
    return switch (asked.whole) {
      true => file.lineCount,
      false => 0,
      null => file.takenLines,
    };
  }

  /// See [takenShareProvider].
  ({int all, int taken}) shareOf(SheetFile file) => file.lineCount == 0
      ? (all: 1, taken: takes(file) ?? true ? 1 : 0)
      : (all: file.lineCount, taken: takenLines(file));

  /// Whether all, some or nothing of [file] is taken.
  bool? takes(SheetFile file) {
    if (file.changes.isEmpty || !file.byLine) {
      final whole = asked[file.path]?.whole;
      if (whole != null) return whole;
      return file.inIndex && file.onDisk ? null : file.inIndex;
    }
    final taken = takenLines(file);
    if (taken == 0) return false;
    return taken == file.changes.length ? true : null;
  }
}

/// The way of the changes of a repository into its index and back.
final stagingProvider =
    NotifierProvider.family<Staging, StagingState, RepoLocation>(Staging.new);

/// The files as the view shows them: held while git catches up, with the lines
/// read meanwhile.
final shownFilesProvider = Provider.autoDispose
    .family<List<SheetFile>, RepoLocation>((ref, repo) {
      final now = ref.watch(changesProvider(repo)).value ?? const [];
      final held = ref.watch(stagingProvider(repo).select((s) => s.held));
      if (held == null) return now;
      if (held.every((file) => file.isRead)) return held;
      final read = {
        for (final file in now)
          if (file.isRead) file.path: file,
      };
      return [
        for (final file in held) file.isRead ? file : read[file.path] ?? file,
      ];
    });

/// How many of the changed lines are taken; a file without lines counts as one.
final takenShareProvider = Provider.autoDispose
    .family<({int all, int taken}), RepoLocation>((ref, repo) {
      final staging = ref.watch(stagingProvider(repo));
      var all = 0;
      var taken = 0;
      for (final file in ref.watch(shownFilesProvider(repo))) {
        final share = staging.shareOf(file);
        all += share.all;
        taken += share.taken;
      }
      return (all: all, taken: taken);
    });

/// Whether there is something to commit.
final hasTakenProvider = Provider.autoDispose.family<bool, RepoLocation>((
  ref,
  repo,
) {
  final staging = ref.watch(stagingProvider(repo));
  return ref
      .watch(shownFilesProvider(repo))
      .any((file) => staging.takes(file) != false);
});

sealed class _Request {
  const _Request({required this.take});
  final bool take;
}

final class _Files extends _Request {
  const _Files(this.files, {required super.take});
  final List<SheetFile> files;
}

final class _Lines extends _Request {
  const _Lines(this.file, this.lines, {required super.take});
  final SheetFile file;
  final List<SheetLine> lines;
}

/// Shows each request at once and writes them in order, one at a time. The
/// index stays the only truth: at the end the files are read again, and what
/// could not be written goes back with the reason.
class Staging extends Notifier<StagingState> {
  Staging(this.repo);

  final RepoLocation repo;
  final List<_Request> _queue = [];

  /// Files read for this run of requests, with their index as written since.
  final Map<String, ({List<IndexLine> lines, Set<IndexLine> index})> _read = {};
  Future<bool>? _run;
  bool _refused = false;

  @override
  StagingState build() => const StagingState();

  /// Ends when git has all that was asked so far, with whether it took it.
  Future<bool> get settled => _run ?? Future.value(true);

  void takeFiles(List<SheetFile> files, {required bool take}) {
    if (!_accepts || files.isEmpty) return;
    _ask(_Files(files, take: take), {
      for (final file in files) file.path: (whole: take, lines: const {}),
    });
  }

  /// [lines] of [file], or the file when it is taken as one.
  void takeLines(
    SheetFile file,
    Iterable<SheetLine> lines, {
    required bool take,
  }) {
    if (!_accepts) return;
    if (!file.byLine) return takeFiles([file], take: take);
    final changed = [
      for (final line in lines)
        if (line.isChange && state.isTaken(file, line) != take) line,
    ];
    if (changed.isEmpty) return;
    final before = state.asked[file.path];
    _ask(_Lines(file, changed, take: take), {
      file.path: (
        whole: before?.whole,
        lines: {...?before?.lines, for (final line in changed) line: take},
      ),
    });
  }

  /// A commit takes the index as it is.
  bool get _accepts => !ref.read(commitActionProvider).contains(repo.id);

  void _ask(
    _Request request,
    Map<String, ({bool? whole, Map<SheetLine, bool> lines})> asked,
  ) {
    state = StagingState(
      held: state.held ?? ref.read(changesProvider(repo)).value,
      asked: {...state.asked, ...asked},
    );
    _queue.add(request);
    _run ??= _work();
  }

  Future<bool> _work() async {
    _refused = false;
    // Requests made while the files are read again start another round.
    while (_queue.isNotEmpty) {
      while (_queue.isNotEmpty) {
        await _writeNext();
        if (!ref.mounted) return false;
      }
      _read.clear();
      await ref.read(actionRunnerProvider).refreshOnly(repo, const {
        RefreshScope.status,
        RefreshScope.workingCopy,
      });
      if (ref.mounted && ref.exists(changesProvider(repo))) {
        try {
          await ref.read(changesProvider(repo).notifier).caughtUp();
        } on Object {
          // The view shows the error, with a way to try again.
        }
      }
      if (!ref.mounted) return false;
    }
    state = const StagingState();
    _run = null;
    return !_refused;
  }

  /// Writes the first request, with those after it that go in one command.
  Future<void> _writeNext() async {
    final first = _queue.first;
    final together = _queue
        .takeWhile(
          (next) => switch ((first, next)) {
            (_Files(), _Files()) => next.take == first.take,
            (_Lines(:final file), _Lines(file: final other)) => file == other,
            _ => false,
          },
        )
        .toList();
    _queue.removeRange(0, together.length);
    if (await _write(together) case final failure? when ref.mounted) {
      if (together.length == 1) return _giveBack(first, failure);
      for (final request in together) {
        if (await _write([request]) case final failure? when ref.mounted) {
          _giveBack(request, failure);
        }
      }
    }
  }

  Future<String?> _write(List<_Request> requests) async {
    final GitResult<void> result;
    try {
      result = switch (requests.first) {
        _Files(:final take) => await _writeFiles([
          for (final request in requests) ...(request as _Files).files,
        ], take: take),
        _Lines(:final file) => await _writeLines(file, requests.cast()),
      };
    } on FormatException catch (error) {
      return error.message == 'Select the whole hunk'
          ? 'the file does not end with a new line, so its last lines go '
                'together.'
          : error.message;
    } on GitReadException catch (error) {
      return error.message;
    } on Object catch (error) {
      // Anything else would leave the queue waiting for ever.
      return '$error';
    }
    if (result is GitSuccess<void> && ref.mounted) {
      final refused = ref.read(refusedFilesProvider(repo.id).notifier);
      if (refused.state.isNotEmpty) {
        refused.state = refused.state.difference({
          for (final request in requests)
            ...switch (request) {
              _Files(:final files) => files.map((f) => f.path),
              _Lines(:final file) => [file.path],
            },
        });
      }
    }
    return switch (result) {
      GitSuccess() => null,
      GitFailure(:final message) => message,
    };
  }

  Future<GitResult<void>> _writeFiles(
    List<SheetFile> files, {
    required bool take,
  }) {
    final git = ref.read(gitWriteOperationsProvider);
    for (final file in files) {
      _read.remove(file.path);
    }
    if (take) {
      return git.stageFiles(repo, {for (final f in files) f.path}.toList());
    }
    return git.unstageFiles(
      repo,
      {
        for (final file in files)
          for (final entry in file.entries)
            if (entry.indexState == WorkingFileState.renamed) ?entry.oldPath,
        for (final file in files) file.path,
      }.toList(),
    );
  }

  Future<GitResult<void>> _writeLines(
    SheetFile file,
    List<_Lines> requests,
  ) async {
    final known = _read.containsKey(file.path);
    final result = await _writeOnce(file, requests);
    // Another program may have changed the index since it was read.
    if (result is GitSuccess<void> || !known) return result;
    return _writeOnce(file, requests);
  }

  Future<GitResult<void>> _writeOnce(
    SheetFile file,
    List<_Lines> requests,
  ) async {
    final path = file.path;
    final (:lines, :index) = _read[path] ??= await _readIndex(path);
    final byLine = {for (final line in lines) line.line.line: line};
    final wanted = {...index};
    for (final request in requests) {
      for (final line in request.lines) {
        final target = byLine[line.line];
        if (target == null) {
          _read.remove(path);
          return const GitFailure(
            GitErrorKind.invalidArgument,
            'The file changed. Look at it again.',
          );
        }
        // Taken, the index has the line when the disk has it.
        final has = request.take ? target.onDisk : target.inHead;
        has ? wanted.add(target) : wanted.remove(target);
      }
    }
    final git = ref.read(gitWriteOperationsProvider);
    final isNew = file.staged?.changeKind == FileChangeKind.added;
    final GitResult<void> result;
    if (wanted.isEmpty && isNew) {
      result = await git.unstageFiles(repo, [path]);
    } else {
      final String? patch;
      try {
        patch = patchToIndex(path, lines, index: index, wanted: wanted);
      } on FormatException {
        _read.remove(path);
        rethrow;
      }
      if (patch == null) return const GitSuccess(null);
      result = await git.stagePatch(repo, patch);
    }
    if (result is GitSuccess<void> && wanted.isNotEmpty) {
      _read[path] = (lines: lines, index: wanted);
    } else {
      _read.remove(path);
    }
    return result;
  }

  Future<({List<IndexLine> lines, Set<IndexLine> index})> _readIndex(
    String path,
  ) async {
    final read = ref.read(workingCopyPatchReaderProvider);
    final (staged, unstaged) = await (
      read(repo, path, staged: true),
      read(repo, path, staged: false),
    ).wait;
    final lines = staged == null && unstaged == null
        ? null
        : composeIndex(staged, unstaged);
    if (lines == null) {
      throw const FormatException('The file changed. Look at it again.');
    }
    return (
      lines: lines,
      index: {
        for (final line in lines)
          if (line.inIndex) line,
      },
    );
  }

  /// Puts what [request] moved back where it was, unless something asked later
  /// is about it too.
  void _giveBack(_Request request, String reason) {
    _refused = true;
    final asked = {...state.asked};
    final files = switch (request) {
      _Files(:final files) => files,
      _Lines(:final file) => [file],
    };
    for (final file in files) {
      final now = asked[file.path];
      if (now == null) continue;
      switch (request) {
        case _Files():
          asked[file.path] = (whole: null, lines: now.lines);
        case _Lines(:final lines):
          asked[file.path] = (
            whole: now.whole,
            lines: {
              ...now.lines,
              for (final line in lines)
                if (now.lines[line] == request.take) line: !request.take,
            },
          );
      }
    }
    state = StagingState(held: state.held, asked: asked);
    final what = switch (request) {
      _Lines(:final lines) when lines.length == 1 => 'the line',
      _Lines(:final lines) => 'the ${lines.length} lines',
      _Files(files: [final file]) => file.path,
      _Files(:final files) => '${files.length} files',
    };
    ref
        .read(actionFeedbackProvider)
        .showActionFailure(
          request.take
              ? 'Could not take $what: $reason'
              : 'Could not bring back $what: $reason',
          label: request.take ? 'Take' : 'Bring back',
        );
  }
}
