import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/conflict_draft_store.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/common/diff_rows.dart';

/// The lines of [text], each with its line ending.
List<String> splitLines(String text) {
  final lines = <String>[];
  var start = 0;
  while (start < text.length) {
    final newline = text.indexOf('\n', start);
    final end = newline < 0 ? text.length : newline + 1;
    lines.add(text.substring(start, end));
    start = end;
  }
  return lines;
}

/// [line] without its line ending.
String withoutEnding(String line) => line.endsWith('\r\n')
    ? line.substring(0, line.length - 2)
    : line.endsWith('\n')
    ? line.substring(0, line.length - 1)
    : line;

/// Characters [line] takes on screen at most. The rest of a long line is not
/// shown.
int cellsOf(String line) {
  final length = math.min(line.length, longDiffLine);
  var cells = length;
  for (var i = 0; i < length; i++) {
    final unit = line.codeUnitAt(i);
    // Another font may draw it, up to twice as wide.
    if (unit < 0x20 || unit > 0x7e) cells++;
  }
  return cells;
}

int _widest(List<String> lines) =>
    lines.fold(0, (widest, line) => math.max(widest, cellsOf(line)));

/// What one segment of the file is in the result.
final class ResultBlock {
  ResultBlock(this.lines, [int? cells]) : _cells = cells;
  final List<String> lines;
  final int? _cells;

  /// Width of the widest line, in characters. After an edit it can be more.
  late final int cells = _cells ?? _widest(lines);
}

/// What the user did so far with the conflicts of one file.
final class ConflictDraft {
  ConflictDraft({
    required Uint8List this.bytes,
    required this.text,
    required this.markerSize,
    this.stop,
  }) : source = bytes,
       segments = MergeConflictParser(markerSize: markerSize).parse(text.text);

  /// The draft that was [kept] for the conflict at [stop], or null when the
  /// two do not go together.
  static ConflictDraft? restored(KeptDraft kept, Object? stop) {
    final ConflictText text;
    try {
      text = ConflictText.decode(kept.source);
    } on FormatException {
      return null;
    }
    final draft = ConflictDraft(
      bytes: kept.source,
      text: text,
      markerSize: kept.markerSize,
      stop: stop,
    );
    final places = Iterable<int>.generate(draft.segments.length);
    if (kept.current < 0 ||
        kept.current >= draft.conflicts.length ||
        !kept.choices.keys.every(draft.conflicts.contains) ||
        !kept.typed.keys.every(places.contains)) {
      return null;
    }
    return draft
      ..bytes = kept.disk
      ..current = kept.current
      ..choices = kept.choices
      .._typed.addAll({
        for (final MapEntry(key: segment, value: lines) in kept.typed.entries)
          segment: ResultBlock(lines),
      });
  }

  /// What to keep of it, or null when nothing was done yet.
  KeptDraft? get kept => choices.isEmpty && _typed.isEmpty
      ? null
      : (
          source: source,
          disk: bytes,
          markerSize: markerSize,
          current: current,
          choices: choices,
          typed: _typed.map((segment, block) => MapEntry(segment, block.lines)),
        );

  /// Called at every change of the result.
  void Function()? onChanged;

  /// What the text was read from.
  final Uint8List source;

  /// What the file held when it was read, null for no file: it is written only
  /// over this.
  Uint8List? bytes;
  final ConflictText text;
  final int markerSize;
  final List<Segment> segments;

  /// The stop of the operation this belongs to.
  final Object? stop;

  /// Places of the conflicts in [segments].
  late final List<int> conflicts = [
    for (final (i, segment) in segments.indexed)
      if (segment is ConflictSegment) i,
  ];

  /// The conflict on screen, by its place in [conflicts].
  int current = 0;

  /// By place in [segments].
  Map<int, Choice> choices = {};
  final Map<int, ResultBlock> _typed = {};
  final Map<int, ResultBlock> _blocks = {};

  /// What a side has in the conflict at [segment], and the number of its first
  /// line in the file of that side. A null [side] is the text before both.
  ({ResultBlock block, int? number}) sideOf(int segment, Choice? side) {
    final conflict = segments[segment] as ConflictSegment;
    return _sides[(segment, side)] ??= (
      block: ResultBlock(
        splitLines(switch (side) {
          null => conflict.base ?? '',
          Choice.ours => conflict.ours,
          _ => conflict.theirs,
        }),
      ),
      number: side == null ? null : _numbers[side]![segment],
    );
  }

  final Map<(int, Choice?), ({ResultBlock block, int? number})> _sides = {};
  late final Map<Choice, List<int>> _numbers = {
    for (final side in [Choice.ours, Choice.theirs]) side: _numbersOf(side),
  };

  List<int> _numbersOf(Choice side) {
    var number = 1;
    final numbers = <int>[];
    for (final segment in segments) {
      numbers.add(number);
      number += '\n'.allMatches(switch (segment) {
        PlainSegment(:final text) => text,
        ConflictSegment(:final ours, :final theirs) =>
          side == Choice.ours ? ours : theirs,
      }).length;
    }
    return numbers;
  }

  bool get hasTyped => _typed.isNotEmpty;
  bool isTyped(int segment) => _typed.containsKey(segment);
  bool isSolved(int segment) =>
      choices.containsKey(segment) || isTyped(segment);
  int get solvedCount => conflicts.where(isSolved).length;

  bool _stale = false;
  void markChangedOnDisk({required bool changed}) {
    if (_stale == changed) return;
    _stale = changed;
    onChanged?.call();
  }

  /// A result can still contain markers from a nested conflict or an edit.
  bool get ready {
    if (_stale || conflicts.isEmpty || !conflicts.every(isSolved)) return false;
    try {
      return countConflictMarkers(text.encode(assemble()), markerSize) == 0;
    } on FormatException {
      return false;
    }
  }

  /// The conflict after [current] that is not solved, going round, or null.
  int? get nextUnsolved {
    for (var i = 1; i < conflicts.length; i++) {
      final index = (current + i) % conflicts.length;
      if (!isSolved(conflicts[index])) return index;
    }
    return null;
  }

  ResultBlock block(int segment) =>
      _typed[segment] ?? (_blocks[segment] ??= ResultBlock(_unedited(segment)));

  List<String> _unedited(int segment) => switch (segments[segment]) {
    PlainSegment(:final text) => splitLines(text),
    final ConflictSegment conflict => switch (choices[segment]) {
      null => const [],
      final choice => splitLines(assembleResolution([conflict], {0: choice})),
    },
  };

  /// Keeps [side] of [segment] after what is kept already, or lets go of it.
  /// What was typed there is gone, and [side] alone takes its place.
  void toggle(int segment, Choice side) {
    final other = side == Choice.ours ? Choice.theirs : Choice.ours;
    final kept = isTyped(segment) ? null : choices[segment];
    final next = switch (kept) {
      null => side,
      _ when kept == side => null,
      _ when kept == other =>
        side == Choice.theirs ? Choice.both : Choice.bothReversed,
      _ => other,
    };
    _blocks.remove(segment);
    _typed.remove(segment);
    next == null ? choices.remove(segment) : choices[segment] = next;
    onChanged?.call();
  }

  /// Solves [segment] with neither side.
  void keepNeither(int segment) {
    choices.remove(segment);
    _typed[segment] = ResultBlock(const []);
    onChanged?.call();
  }

  /// Puts [lines] in the place of the ones [from] up to [to] of [segment].
  void replace(int segment, int from, int to, List<String> lines) {
    final old = block(segment);
    _typed[segment] = ResultBlock([
      ...old.lines.take(from),
      ...lines,
      ...old.lines.skip(to),
    ], math.max(old.cells, _widest(lines)));
    onChanged?.call();
  }

  /// The line ending of the file.
  late final String ending = () {
    final newline = text.text.indexOf('\n');
    return newline > 0 && text.text[newline - 1] == '\r' ? '\r\n' : '\n';
  }();

  /// The lines the [typed] text makes in the place of [old]: the ones that did
  /// not change keep their line ending, and the end of the file stays as it is.
  List<String> linesFor(String typed, List<String> old) {
    if (typed.isEmpty) {
      return old.length == 1 && withoutEnding(old.single).isEmpty ? old : [];
    }
    final now = typed.split('\n');
    String endingOf(String line) => line.substring(withoutEnding(line).length);
    var head = 0;
    while (head < now.length &&
        head < old.length &&
        withoutEnding(old[head]) == now[head]) {
      head++;
    }
    var tail = 0;
    while (tail < now.length - head &&
        tail < old.length - head &&
        withoutEnding(old[old.length - 1 - tail]) ==
            now[now.length - 1 - tail]) {
      tail++;
    }
    return [
      for (final (i, line) in now.indexed)
        line +
            switch (i) {
              _ when i == now.length - 1 =>
                old.isEmpty ? ending : endingOf(old.last),
              _ when i < head && endingOf(old[i]).isNotEmpty => endingOf(
                old[i],
              ),
              _ when i >= now.length - tail => endingOf(
                old[old.length - now.length + i],
              ),
              _ => ending,
            },
    ];
  }

  String assemble() => assembleResolution([
    for (final (i, segment) in segments.indexed)
      if (_typed[i] case final typed?)
        PlainSegment(typed.lines.join())
      else
        segment,
  ], choices);

  /// The side whose last line ends the result, or null.
  Choice? get lastSide {
    final last = segments.length - 1;
    if (_typed[last] case final typed?
        when typed.lines.lastOrNull != _unedited(last).lastOrNull) {
      return null;
    }
    return lastSideWritten(segments, choices);
  }
}

/// Where the segments of a [ConflictDraft] are among the rows of its result. A
/// conflict without lines takes one row, which says so.
final class ResultRows {
  ResultRows(this.draft) {
    var row = 0;
    var number = 1;
    for (final (i, segment) in draft.segments.indexed) {
      final block = draft.block(i);
      starts.add(row);
      numbers.add(number);
      number += block.lines.length;
      row += segment is ConflictSegment && block.lines.isEmpty
          ? 1
          : block.lines.length;
      cells = math.max(cells, block.cells);
    }
    count = row;
  }

  final ConflictDraft draft;

  /// The first row of each segment, and the number of its first line.
  final List<int> starts = [];
  final List<int> numbers = [];
  late final int count;
  int cells = 0;

  int endOf(int segment) =>
      segment + 1 < starts.length ? starts[segment + 1] : count;

  /// The segment [row] is in.
  int segmentAt(int row) {
    var low = 0;
    var high = starts.length - 1;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      starts[middle] <= row ? low = middle : high = middle - 1;
    }
    return low;
  }
}

/// How to resolve a file as a whole: with a side, or with what is on disk.
enum WholeFileChoice { ours, theirs, disk }

/// The work on files in conflict that is not saved yet. It outlives the view:
/// changing file, view or repository loses nothing, nor does closing the app.
final conflictDraftsProvider = Provider((ref) {
  final drafts = ConflictDrafts(store: ref.watch(conflictDraftStoreProvider));
  ref.onDispose(drafts.dispose);
  return drafts;
});

/// Files ready to save at this stop, in addition to those already staged.
final readyConflictCountProvider = Provider.autoDispose
    .family<int, RepoLocation>((ref, repo) {
      final drafts = ref.watch(conflictDraftsProvider)
        ..addListener(ref.invalidateSelf);
      ref.onDispose(() => drafts.removeListener(ref.invalidateSelf));
      final status = ref.watch(repoStatusProvider(repo)).value;
      final stopped = ref.watch(stoppedOperationProvider(repo)).value;
      if (status == null) return 0;
      final stop = (repo.id, status.headSha, stopped?.commit);
      return status.entries.where((entry) {
        if (entry.workingTreeState != WorkingFileState.conflicted) return false;
        return drafts.of(repo, entry.path, stop)?.ready ??
            (drafts.choiceOf(repo, entry.path, stop) != null);
      }).length;
    });

final class ConflictDrafts extends ChangeNotifier {
  ConflictDrafts({ConflictDraftStore? store}) : _store = store;
  final ConflictDraftStore? _store;

  /// How long what is typed waits to be written with what comes after it.
  static const _delay = Duration(milliseconds: 400);

  final _versions = <(RepoId, String), String?>{};
  final _waiting = <(RepoId, String), ({Timer timer, void Function() write})>{};

  /// What the store is busy with.
  final _writing = <Future<void>>{};

  /// The files the store can have something of.
  final _stored = <(RepoId, String)>{};
  final _texts = <(RepoId, String), ConflictDraft>{};
  final _whole = <(RepoId, String), (Object?, WholeFileChoice)>{};
  final _files = <RepoId, String>{};

  /// The work on [path] at this [stop], and not at an earlier one.
  ConflictDraft? of(RepoLocation repo, String path, Object? stop) =>
      switch (_texts[(repo.id, path)]) {
        final draft? when draft.stop == stop => draft,
        _ => null,
      };

  /// The work on [path] the app was closed with, if the conflict is the same.
  /// After this [of] has it.
  Future<void> restore(RepoLocation repo, String path, Object? stop) async {
    final store = _store;
    if (store == null) return;
    final key = (repo.id, path);
    final (:versions, draft: kept) = await store.read(repo, path);
    _versions[key] = versions;
    if (kept == null) return;
    _stored.add(key);
    final draft = ConflictDraft.restored(kept, stop);
    // The view can have read the file twice at once.
    if (draft != null && of(repo, path, stop) == null) _hold(repo, path, draft);
  }

  void keep(RepoLocation repo, String path, ConflictDraft draft) {
    _hold(repo, path, draft);
    if (draft.kept != null || _stored.contains((repo.id, path))) {
      _changed(repo, path);
    }
  }

  void _hold(RepoLocation repo, String path, ConflictDraft draft) {
    _texts[(repo.id, path)] = draft;
    notifyListeners();
    draft.onChanged = () {
      if (_texts[(repo.id, path)] != draft) return;
      notifyListeners();
      _changed(repo, path);
    };
  }

  void _changed(RepoLocation repo, String path) {
    final key = (repo.id, path);
    final store = _store;
    if (store == null || _waiting.containsKey(key)) return;
    void write() {
      _waiting.remove(key)?.timer.cancel();
      final versions = _versions[key];
      if (versions == null) return;
      _stored.add(key);
      _track(store.write(repo, path, versions, _texts[key]?.kept));
    }

    _waiting[key] = (timer: Timer(_delay, write), write: write);
  }

  void _track(Future<void> writing) {
    _writing.add(writing);
    unawaited(writing.whenComplete(() => _writing.remove(writing)));
  }

  /// Writes now what waits to be written, and completes once it is kept.
  Future<void> flush() async {
    for (final waiting in _waiting.values.toList()) {
      waiting.write();
    }
    await Future.wait(_writing.toList());
  }

  @override
  void dispose() {
    unawaited(flush());
    super.dispose();
  }

  /// What was chosen for [path] at this [stop], and not at an earlier one.
  WholeFileChoice? choiceOf(RepoLocation repo, String path, Object? stop) =>
      switch (_whole[(repo.id, path)]) {
        (final at, final choice) when at == stop => choice,
        _ => null,
      };

  void choose(
    RepoLocation repo,
    String path,
    Object? stop,
    WholeFileChoice? choice,
  ) {
    if (choice == null) {
      _whole.remove((repo.id, path));
    } else {
      _whole[(repo.id, path)] = (stop, choice);
    }
    notifyListeners();
  }

  /// The files of [repo] with typed text that is not saved.
  List<String> typedIn(RepoLocation repo) => [
    for (final MapEntry(key: (id, path), value: draft) in _texts.entries)
      if (id == repo.id && draft.hasTyped) path,
  ];

  /// The file of [repo] last on screen.
  String? fileOf(RepoLocation repo) => _files[repo.id];
  void show(RepoLocation repo, String path) => _files[repo.id] = path;

  void forget(RepoLocation repo, String path) {
    final key = (repo.id, path);
    _texts.remove(key);
    _whole.remove(key);
    notifyListeners();
    _waiting.remove(key)?.timer.cancel();
    if (_stored.remove(key)) {
      _track(_store!.write(repo, path, _versions[key] ?? '', null));
    }
  }

  void forgetAll(RepoLocation repo) {
    _texts.removeWhere((key, _) => key.$1 == repo.id);
    _whole.removeWhere((key, _) => key.$1 == repo.id);
    notifyListeners();
    _waiting.removeWhere((key, waiting) {
      if (key.$1 != repo.id) return false;
      waiting.timer.cancel();
      return true;
    });
    _stored.removeWhere((key) => key.$1 == repo.id);
    if (_store case final store?) _track(store.clear(repo));
  }
}
