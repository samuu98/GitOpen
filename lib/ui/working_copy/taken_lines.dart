import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/sheet_place.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// What the commit takes, in words.
String countTaken(
  List<SheetFile> files,
  StagingState staging,
) {
  var lines = 0;
  var others = 0;
  for (final file in files) {
    if (file.lineCount == 0) {
      if (staging.takes(file) != false) others++;
      continue;
    }
    lines += staging.takenLines(file);
  }
  return switch ((lines, others)) {
    (0, 0) => 'Nothing taken yet',
    (_, 0) => '${countLines(lines)} taken',
    (0, 1) => '1 file taken',
    (0, _) => '$others files taken',
    (_, 1) => '${countLines(lines)} and 1 more file taken',
    _ => '${countLines(lines)} and $others more files taken',
  };
}

/// A file with taken lines. Those that are not read yet have their room.
class _Taken implements Placed {
  _Taken(this.file, this.lines, this.count, {required this.older});
  final SheetFile file;
  final List<DiffLine> lines;
  final int count;
  final bool older;

  /// Its name in the list.
  int row = 0;

  @override
  String get path => file.path;
  @override
  double top = 0;
  @override
  double height = 0;
  @override
  bool get isComing => !file.isRead;
}

/// The lines taken, under the name of their file.
class TakenLines extends ConsumerStatefulWidget {
  const TakenLines({
    required this.repo,
    super.key,
  });
  final RepoLocation repo;

  static const _edge = 4.0;

  static ({TextStyle code, double line, double name}) _sizes(
    BuildContext context,
  ) {
    final typography = AppTypography.of(context);
    final code = typography.mono.copyWith(fontSize: 11, height: 1.45);
    return (
      code: code,
      line: math.max(18, DiffMetrics.heightOf(context, code) + 2),
      name: DiffMetrics.heightOf(context, typography.bodyStrong) + 14,
    );
  }

  static double minimumHeight(BuildContext context) {
    final sizes = _sizes(context);
    return _edge + sizes.name + 3 * sizes.line;
  }

  @override
  ConsumerState<TakenLines> createState() => _TakenLinesState();
}

class _TakenLinesState extends ConsumerState<TakenLines> {
  late final ScrollController _scroll = ScrollController()
    ..addListener(_askForLines);
  List<_Taken> _taken = const [];
  bool _asked = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _layOut(
    List<SheetFile> files, {
    required double name,
    required double line,
    required double warning,
  }) {
    final staging = ref.watch(stagingProvider(widget.repo));
    final refused = ref.watch(refusedFilesProvider(widget.repo.id));
    final before = _taken;
    final taken = <_Taken>[];
    var row = 0;
    var top = TakenLines._edge;
    for (final file in files) {
      final lines = [
        for (final l in file.changes)
          if (staging.isTaken(file, l)) l.line,
      ];
      final count = file.isRead ? lines.length : staging.takenLines(file);
      final isWhole = file.lineCount == 0 && staging.takes(file) != false;
      if (count == 0 && !isWhole) continue;
      // An addition present only in the index has no line number on disk.
      final older =
          file.inIndex &&
          file.onDisk &&
          !staging.asked.containsKey(file.path) &&
          (refused.contains(file.path) ||
              lines.any(
                (l) => l.kind == DiffLineKind.addition && l.newLine == null,
              ));
      taken.add(
        _Taken(file, lines, count, older: older)
          ..row = row
          ..top = top
          ..height = name + (older ? warning : 0) + count * line,
      );
      row += 1 + count;
      top += taken.last.height;
    }
    _taken = taken;
    if (_scroll.hasClients) {
      final moved = movedSince(before, taken, _scroll.offset);
      if (moved != 0) _scroll.position.correctBy(moved);
    }
    _askForLines();
  }

  /// Has the lines on screen read, once it is drawn.
  void _askForLines() {
    if (_asked) return;
    _asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _asked = false;
      if (!mounted) return;
      ref
          .read(changesProvider(widget.repo).notifier)
          .want(ChangesPart.commit, _onScreen());
    });
  }

  List<String> _onScreen() {
    if (_taken.isEmpty || !_scroll.hasClients) return const [];
    final start = _scroll.offset;
    final end = start + _scroll.position.viewportDimension;
    return [
      for (final file in _taken.getRange(
        placedAt(_taken, start),
        placedAt(_taken, end) + 1,
      ))
        file.path,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final (:code, line: lineHeight, name: nameHeight) =
        TakenLines._sizes(context);
    final files = ref.watch(shownFilesProvider(widget.repo));
    final warning = 2 * DiffMetrics.heightOf(context, typography.caption) + 10;
    _layOut(files, name: nameHeight, line: lineHeight, warning: warning);
    if (_taken.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(
            files.isNotEmpty
                ? 'Click a line on the left, and it comes here.'
                : '',
            textAlign: TextAlign.center,
            style: typography.body.copyWith(color: palette.fg2),
          ),
        ),
      );
    }
    final rows = _taken.last.row + 1 + _taken.last.count;
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(vertical: TakenLines._edge),
      itemCount: rows,
      itemExtentBuilder: (index, _) => index >= rows
          ? null
          : _fileAt(index).row == index
          ? nameHeight + (_fileAt(index).older ? warning : 0)
          : lineHeight,
      itemBuilder: (context, index) {
        final taken = _fileAt(index);
        if (taken.row == index) return _name(taken, typography, palette);
        final line = taken.lines.elementAtOrNull(index - taken.row - 1);
        return line == null
            ? const SizedBox.shrink()
            : _codeRow(line, code, palette);
      },
    );
  }

  _Taken _fileAt(int row) {
    var low = 0;
    var high = _taken.length - 1;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      if (_taken[middle].row > row) {
        high = middle - 1;
      } else {
        low = middle;
      }
    }
    return _taken[low];
  }

  Widget _name(_Taken taken, AppTypography typography, AppPalette palette) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 9, 18, 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    taken.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                ),
                const SizedBox(width: 10),
                if (taken.older)
                  AppButton.secondary(
                    label: 'Take file',
                    compact: true,
                    onPressed: () => ref
                        .read(stagingProvider(widget.repo).notifier)
                        .takeFiles([taken.file], take: true),
                  )
                else
                  Text(
                    taken.count == 0 ? 'whole file' : countLines(taken.count),
                    style: typography.body.copyWith(color: palette.fg2),
                  ),
              ],
            ),
            if (taken.older)
              Text(
                'These lines are older than the file on disk.',
                style: typography.caption.copyWith(color: palette.accentWarn),
              ),
          ],
        ),
      );

  Widget _codeRow(DiffLine line, TextStyle code, AppPalette palette) {
    final added = line.kind == DiffLineKind.addition;
    final text = line.content.length > longDiffLine
        ? line.content.substring(0, longDiffLine)
        : line.content;
    return ColoredBox(
      color: added ? palette.addedBg : palette.removedBg,
      child: Padding(
        padding: const EdgeInsets.only(left: 18),
        child: Text(
          '${added ? '+' : '-'}  $text',
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: code.copyWith(color: palette.fg0),
        ),
      ),
    );
  }
}
