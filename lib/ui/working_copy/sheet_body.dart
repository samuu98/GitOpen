import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/common/diff_strips.dart';
import 'package:gitopen/ui/common/image_diff_view.dart';
import 'package:gitopen/ui/common/measured_height.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/truncated_diff_banner.dart';
import 'package:gitopen/ui/common/windowed_column.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/sheet_layout.dart';
import 'package:gitopen/ui/working_copy/sheet_lines.dart';
import 'package:gitopen/ui/working_copy/sheet_place.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// What an open file shows under its name: its blocks, or what there is to say
/// or to see instead.
class SheetBody extends ConsumerWidget {
  const SheetBody({
    required this.repo,
    required this.layout,
    required this.item,
    required this.index,
    required this.width,
    required this.staging,
    required this.selection,
    required this.canPatch,
    required this.currentBlock,
    required this.markOf,
    required this.onLine,
    required this.onMenu,
    required this.onBlock,
    required this.onPatch,
    required this.onChanged,
    super.key,
  });
  final RepoLocation repo;
  final SheetLayout layout;
  final SheetItem item;

  /// Of [item] in the sheet.
  final int index;
  final double width;
  final StagingState staging;
  final DiffSelection selection;

  /// Whether some lines can be stashed or discarded.
  final bool Function(Iterable<SheetLine> lines) canPatch;
  final SheetBlock? currentBlock;
  final LineMark Function(SheetLine line) markOf;
  final ValueChanged<SheetStop> onLine;
  final void Function(SheetStop stop, Offset at) onMenu;
  final ValueChanged<SheetBlock> onBlock;
  final void Function(SheetBlock block, PatchAction action) onPatch;

  /// Something here has another height now.
  final VoidCallback onChanged;

  SheetFile get _file => item.file!;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_file.isRead) {
      return _Unread(
        height: item.height - layout.header - 1,
        top: layout.blockHeader,
        line: layout.line,
      );
    }
    final top = item.top + layout.header + 1;
    final tops = <double>[];
    var at = top;
    for (final height in item.blocks) {
      tops.add(at);
      at += height;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_file.blocks.isNotEmpty)
          WindowedColumn(
            top: top,
            extents: item.blocks,
            itemBuilder: (context, i) => _block(i, tops[i]),
          ),
        if (hasTail(_file)) ...[
          MeasuredHeight(
            onHeight: (height) {
              final tails = ref.read(sheetPlaceProvider(repo)).tails;
              if (tails[item.path] == height) return;
              tails[item.path] = height;
              onChanged();
            },
            child: _tail(context, ref),
          ),
          const SizedBox(height: SheetLayout.underLines),
        ],
      ],
    );
  }

  Widget _tail(BuildContext context, WidgetRef ref) {
    if (_file.isBinary && isImagePath(_file.path)) {
      return ImageDiffView(
        repo: repo,
        oldPath: _file.oldPath ?? _file.path,
        newPath: _file.path,
        oldRevision: const FileRevisionHead(),
        newRevision: _file.onDisk
            ? const FileRevisionWorkingTree()
            : const FileRevisionIndex(),
      );
    }
    if (_file.truncated) {
      return TruncatedDiffBanner(
        onLoadFull: () => ref
            .read(shownInFullProvider(repo).notifier)
            .update((paths) => {...paths, _file.path}),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(40, 10, 12, 0),
      child: Text(
        _file.note!,
        style: AppTypography.of(
          context,
        ).body.copyWith(color: AppPalette.of(context).fg2),
      ),
    );
  }

  Widget _block(int i, double top) {
    final block = _file.blocks[i];
    final patches = canPatch(block.changes);
    SheetStop stopOf(SheetLine? line) => (item: item, block: block, line: line);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetBlockHeader(
          block: block,
          current: block == currentBlock,
          height: layout.blockHeader,
          taken: block.changes.every((line) => staging.isTaken(_file, line)),
          onTake: () => onBlock(block),
          onMenu: (details) => onMenu(stopOf(null), details.globalPosition),
          onStash: patches ? () => onPatch(block, PatchAction.stash) : null,
          onDiscard: patches ? () => onPatch(block, PatchAction.discard) : null,
        ),
        DiffStrips(
          rows: layout.rowsOf(block),
          width: width,
          place: (
            top: top + layout.blockHeader,
            selection: selection,
            key: (index, i),
          ),
          language: languageForPath(_file.path),
          roomUnder: SheetLayout.underLines,
          onShowInFull: (lines) {
            layout.showInFull(block, lines);
            onChanged();
          },
          wrapRows: (pieces, lineHeight, rows) => SheetLines(
            pieces: pieces,
            lines: [
              for (final piece in pieces)
                switch (piece == null ? null : block[piece.line]) {
                  final line? when line.isChange => line,
                  _ => null,
                },
            ],
            lineHeight: lineHeight,
            isTaken: (line) => staging.isTaken(_file, line),
            markOf: markOf,
            onTap: (line) => onLine(stopOf(line)),
            onMenu: (line, at) => onMenu(stopOf(line), at),
            child: rows,
          ),
        ),
      ],
    );
  }
}

/// The place of lines that are still being read.
class _Unread extends StatelessWidget {
  const _Unread({required this.height, required this.top, required this.line});
  final double height;
  final double top;
  final double line;

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
    child: Semantics(
      label: 'Reading the changes',
      child: SizedBox(
        height: height,
        child: CustomPaint(
          painter: _Bars(top, line, AppPalette.of(context).bg3),
        ),
      ),
    ),
  );
}

class _Bars extends CustomPainter {
  const _Bars(this.top, this.line, this.color);
  final double top;
  final double line;
  final Color color;

  /// A long file needs no more to fill the screen on the way to it.
  static const _most = 200;

  @override
  void paint(Canvas canvas, Size size) {
    final count = math.min(_most, (size.height - top) ~/ line);
    for (var i = 0; i < count; i++) {
      final share = SkeletonList.widths[i % SkeletonList.widths.length];
      canvas.drawRRect(
        RRect.fromLTRBR(
          66,
          top + i * line + line * .3,
          66 + (size.width - 66) * share * .5,
          top + i * line + line * .7,
          const Radius.circular(3),
        ),
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_Bars old) =>
      top != old.top || line != old.line || color != old.color;
}
