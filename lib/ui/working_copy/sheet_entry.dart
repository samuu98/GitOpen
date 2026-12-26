import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/diff_selection.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/sheet_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_body.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/sheet_layout.dart';
import 'package:gitopen/ui/working_copy/sheet_lines.dart';
import 'package:gitopen/ui/working_copy/sheet_menus.dart';
import 'package:gitopen/ui/working_copy/sheet_taking.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// One file of the sheet with its lines, or a folder.
class SheetEntry extends StatelessWidget {
  const SheetEntry({
    required this.sheet,
    required this.repo,
    required this.layout,
    required this.index,
    required this.width,
    required this.staging,
    required this.cursor,
    required this.selection,
    required this.actions,
    required this.taking,
    required this.menus,
    required this.onSetOpen,
    required this.onGo,
    required this.onLine,
    required this.onMenu,
    required this.onChanged,
    super.key,
  });

  /// Of the whole sheet: a question or an action goes on when this entry is
  /// drawn no more.
  final BuildContext sheet;
  final RepoLocation repo;
  final SheetLayout layout;
  final int index;
  final double width;
  final StagingState staging;

  /// Where the keys are, when that is in this entry.
  final SheetStop? cursor;
  final DiffSelection selection;
  final SheetActions actions;
  final SheetTaking taking;
  final SheetMenus menus;
  final void Function(SheetItem item, {required bool open}) onSetOpen;

  /// The pointer chose a place, or null for only the sheet.
  final ValueChanged<SheetStop?> onGo;
  final ValueChanged<SheetStop> onLine;
  final void Function(SheetStop stop, Offset at) onMenu;
  final VoidCallback onChanged;

  SheetItem get _item => layout.items[index];

  /// All that [build] draws from.
  Object get version {
    final item = _item;
    return (
      layout.revision,
      width,
      index,
      item.file,
      (item.name, item.depth, item.closed),
      item.top,
      item.height,
      staging.asked[item.path],
      cursor == null ? null : (cursor!.block, cursor!.line),
      taking.marked?.path == item.path ? taking.marked : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final file = item.file;
    final here = (item: item, block: null, line: null);
    final onHeader = cursor != null && cursor!.block == null;
    void toggleOpen() => onSetOpen(item, open: item.closed);
    if (file == null) {
      return SheetFolder(
        name: item.name,
        indent: item.depth * 14,
        height: layout.folder,
        closed: item.closed,
        current: onHeader,
        onToggleOpen: toggleOpen,
        onMenu: (details) => onMenu(here, details.globalPosition),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetFileHeader(
          file: file,
          name: item.name,
          indent: item.depth * 14,
          height: layout.header,
          closed: item.closed,
          current: onHeader,
          takes: staging.takes(file),
          takenLines: staging.takenLines(file),
          onToggleOpen: toggleOpen,
          onTake: () {
            onGo(here);
            taking.toggleFiles(sheet, [file]);
          },
          onMenu: (details) => onMenu(here, details.globalPosition),
          onStash: file.isConflicted
              ? null
              : () => unawaited(actions.stashFile(sheet, file)),
          onDiscard: file.onDisk && !file.isConflicted
              ? () => unawaited(actions.discardFile(sheet, file))
              : null,
        ),
        SizedBox(
          height: 1,
          child: ColoredBox(color: AppPalette.of(context).border),
        ),
        if (!item.closed)
          SheetBody(
            repo: repo,
            layout: layout,
            item: item,
            index: index,
            width: width,
            staging: staging,
            selection: selection,
            currentBlock: cursor?.line == null ? cursor?.block : null,
            canPatch: (lines) => actions.onlyOnDisk(file, lines).isNotEmpty,
            markOf: (line) => cursor != null && identical(cursor!.line, line)
                ? LineMark.current
                : taking.isMarked(file, line)
                ? LineMark.marked
                : LineMark.none,
            onLine: onLine,
            onMenu: onMenu,
            onBlock: (block) {
              onGo(null);
              taking.toggleBlock(sheet, item, block);
            },
            onPatch: (block, action) =>
                menus.patch(sheet, file, block.changes, action, block: true),
            onChanged: onChanged,
          ),
      ],
    );
  }
}
