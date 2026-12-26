import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/application/working_copy/ignore_pattern.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_actions.dart';
import 'package:gitopen/ui/working_copy/sheet_layout.dart';
import 'package:gitopen/ui/working_copy/sheet_taking.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// The menus of the sheet, of its files and of their lines.
class SheetMenus {
  SheetMenus(this._ref, this._repo, this._actions, this._taking);
  final WidgetRef _ref;
  final RepoLocation _repo;
  final SheetActions _actions;
  final SheetTaking _taking;

  StagingState get _staging => _ref.read(stagingProvider(_repo));

  void patch(
    BuildContext context,
    SheetFile file,
    Iterable<SheetLine> lines,
    PatchAction action, {
    required bool block,
  }) {
    _taking.unmark();
    unawaited(_actions.patch(context, file, lines, action, block: block));
  }

  /// The menu of what is at [stop], and what is chosen in it. It is about one
  /// side of a replaced line only when asked for with [oneSide].
  Future<void> open(
    BuildContext context,
    SheetStop stop,
    Offset at, {
    bool oneSide = false,
  }) async {
    final file = stop.item.file!;
    final block = stop.block;
    final line = stop.line;
    if (block == null || !file.byLine) return _openFile(context, file, at);
    final lines = line == null
        ? block.changes.toList()
        : _taking.together(file, line, oneSide: oneSide);
    final isReplaced = line != null && file.whole(line).length > 1;
    bool areTaken(Iterable<SheetLine> lines) =>
        lines.every((line) => _staging.isTaken(file, line));
    final taken = areTaken(lines);
    final chosen = await showLineMenu(
      context,
      at,
      what: line == null
          ? 'block'
          : oneSide && isReplaced
          ? 'one side'
          : !_taking.isMarked(file, line) || lines.length == 1
          ? 'line'
          : '${lines.length} lines',
      taken: taken,
      blockTaken: line == null ? null : areTaken(block.changes),
      canPatch: _actions.onlyOnDisk(file, lines).isNotEmpty,
    );
    if (!context.mounted) {
      return switch (chosen) {
        LineChoice.take || LineChoice.block => _actions.sayGone('Take'),
        LineChoice.stash => _actions.sayGone(PatchAction.stash.label),
        LineChoice.discard => _actions.sayGone(PatchAction.discard.label),
        LineChoice.copy || null => null,
      };
    }
    switch (chosen) {
      case LineChoice.take:
        _taking
          ..unmark()
          ..takeLines(file, lines, take: !taken);
      case LineChoice.block:
        _taking.toggleBlock(context, stop.item, block);
      case LineChoice.copy:
        // The other side of a replaced line was not pointed at.
        final copied = line == null || _taking.isMarked(file, line)
            ? lines
            : [line];
        await Clipboard.setData(
          ClipboardData(text: copied.map((l) => l.line.content).join('\n')),
        );
      case LineChoice.stash:
        patch(context, file, lines, PatchAction.stash, block: line == null);
      case LineChoice.discard:
        patch(context, file, lines, PatchAction.discard, block: line == null);
      case null:
    }
  }

  Future<void> openFolder(
    BuildContext context,
    String path,
    Offset at,
    List<SheetFile> shown,
  ) async {
    final files = shown.where((file) => file.path.startsWith(path)).toList();
    if (files.isEmpty) return;
    final staging = _staging;
    final newFile = files
        .where(
          (file) => file.isUntracked && staging.takes(file) != true,
        )
        .firstOrNull;
    final choice = await AppContextMenu.show<FileChoice>(
      context,
      globalPosition: at,
      entries: [
        if (files.any((file) => staging.takes(file) != true))
          const AppMenuItem(
            value: FileChoice.take,
            label: 'Take folder',
            icon: Icons.add_circle_outline,
          ),
        if (files.any((file) => staging.takes(file) != false))
          const AppMenuItem(
            value: FileChoice.back,
            label: 'Bring back folder',
            icon: Icons.remove_circle_outline,
          ),
        if (newFile != null && ignorePattern(path, IgnoreTarget.folder) != null)
          const AppMenuItem(
            value: FileChoice.ignoreFolder,
            label: 'Ignore this folder',
            icon: Icons.visibility_off_outlined,
          ),
      ],
    );
    if (!context.mounted || choice == null) return;
    if (choice == FileChoice.ignoreFolder) {
      await _actions.ignore(
        context,
        newFile!,
        IgnoreTarget.folder,
        folder: path,
      );
    } else {
      await _taking.takeFiles(context, files, take: choice == FileChoice.take);
    }
  }

  Future<void> _openFile(
    BuildContext context,
    SheetFile file,
    Offset at,
  ) async {
    final chosen = await showFileMenu(
      context,
      at,
      file,
      takes: _staging.takes(file),
    );
    if (!context.mounted) return;
    switch (chosen) {
      case FileChoice.take:
        await _taking.takeFiles(context, [file], take: true);
      case FileChoice.back:
        await _taking.takeFiles(context, [file], take: false);
      case FileChoice.stash:
        await _actions.stashFile(context, file);
      case FileChoice.history:
        _actions.openHistory(file);
      case FileChoice.ignoreFile:
        await _actions.ignore(context, file, IgnoreTarget.file);
      case FileChoice.ignoreEnding:
        await _actions.ignore(context, file, IgnoreTarget.ending);
      case FileChoice.ignoreFolder:
        await _actions.ignore(context, file, IgnoreTarget.folder);
      case FileChoice.discard:
        await _actions.discardFile(context, file);
      case null:
    }
  }

  /// The menu for [shown], the files the filter leaves. What is chosen is
  /// returned, for the caller to open and close them.
  Future<SheetChoice?> openSheet(
    BuildContext anchor,
    List<SheetFile> shown, {
    required bool tight,
  }) async {
    final asTree = _ref.read(appSettingsProvider).fileListsAsTree;
    final split = _ref.read(diffViewModeProvider) == DiffViewMode.sideBySide;
    final chosen = await showSheetMenu(
      anchor,
      canBringBack: shown.any((f) => _staging.takes(f) != false),
      canDiscard: _ref
          .read(shownFilesProvider(_repo))
          .any(
            (f) => f.onDisk && !f.isConflicted,
          ),
      drawn: tight
          ? (
              words: _ref.read(wordDiffEnabledProvider),
              split: split,
              tree: asTree,
            )
          : null,
    );
    if (!anchor.mounted) return null;
    switch (chosen) {
      case SheetChoice.back:
        await _taking.takeFiles(anchor, shown, take: false);
      case SheetChoice.words:
        _ref.read(wordDiffEnabledProvider.notifier).update((on) => !on);
      case SheetChoice.split:
        _ref.read(diffViewModeProvider.notifier).state = split
            ? DiffViewMode.unified
            : DiffViewMode.sideBySide;
      case SheetChoice.tree:
        await _ref
            .read(appSettingsProvider.notifier)
            .setFileListsAsTree(!asTree);
      case SheetChoice.discard:
        await _actions.discardAll(anchor);
      case SheetChoice.close || SheetChoice.open || null:
    }
    return chosen;
  }
}

enum LineChoice { take, block, copy, stash, discard }

/// The menu of [what], some lines or a block.
Future<LineChoice?> showLineMenu(
  BuildContext context,
  Offset at, {
  required String what,
  required bool taken,
  required bool canPatch,

  /// Whether the block of a line is taken, or null in the menu of a block.
  bool? blockTaken,
}) => AppContextMenu.show(
  context,
  globalPosition: at,
  entries: [
    AppMenuItem(
      value: LineChoice.take,
      label: taken ? 'Bring back $what' : 'Take $what',
      icon: taken ? Icons.undo : Icons.add,
    ),
    if (blockTaken != null)
      AppMenuItem(
        value: LineChoice.block,
        label: blockTaken ? 'Bring back block' : 'Take block',
        icon: blockTaken ? Icons.undo : Icons.playlist_add,
      ),
    AppMenuItem(
      value: LineChoice.copy,
      label: 'Copy $what',
      icon: Icons.copy,
    ),
    if (canPatch) ...[
      const AppMenuDivider(),
      AppMenuItem(
        value: LineChoice.stash,
        label: 'Stash $what',
        icon: Icons.inventory_outlined,
      ),
      AppMenuItem(
        value: LineChoice.discard,
        label: 'Discard $what',
        icon: Icons.delete_outline,
        danger: true,
      ),
    ],
  ],
);

enum FileChoice {
  take,
  back,
  stash,
  history,
  ignoreFile,
  ignoreEnding,
  ignoreFolder,
  discard,
}

Future<FileChoice?> showFileMenu(
  BuildContext context,
  Offset at,
  SheetFile file, {
  required bool? takes,
}) => AppContextMenu.show(
  context,
  globalPosition: at,
  entries: prioritizeMenu(
    [
      if (takes != true)
        const AppMenuItem(
          value: FileChoice.take,
          label: 'Take file',
          icon: Icons.add_circle_outline,
        ),
      if (takes != false)
        const AppMenuItem(
          value: FileChoice.back,
          label: 'Bring back file',
          icon: Icons.remove_circle_outline,
        ),
      const AppMenuDivider(),
      // Git has no version of a file in conflict to go back to.
      if (!file.isConflicted)
        const AppMenuItem(
          value: FileChoice.stash,
          label: 'Stash file…',
          icon: Icons.inventory_outlined,
        ),
      if (!file.path.endsWith('/'))
        const AppMenuItem(
          value: FileChoice.history,
          label: 'File history',
          icon: Icons.history,
        ),
      // Git goes on with a file it has, whatever is ignored.
      if (file.isUntracked && takes != true) ...[
        const AppMenuDivider(),
        for (final (value, target, label) in [
          (FileChoice.ignoreFile, IgnoreTarget.file, 'Ignore this file'),
          (
            FileChoice.ignoreEnding,
            IgnoreTarget.ending,
            'Ignore all *.${endingOf(file.path)}',
          ),
          (FileChoice.ignoreFolder, IgnoreTarget.folder, 'Ignore this folder'),
        ])
          if (ignorePattern(file.path, target) != null)
            AppMenuItem(
              value: value,
              label: label,
              icon: Icons.visibility_off_outlined,
            ),
      ],
      if (file.onDisk && !file.isConflicted) ...[
        const AppMenuDivider(),
        AppMenuItem(
          value: FileChoice.discard,
          label: file.isUntracked ? 'Delete file' : 'Discard changes',
          icon: Icons.delete_outline,
          danger: true,
        ),
      ],
    ],
    [
      FileChoice.take,
      FileChoice.back,
      if (file.isUntracked) FileChoice.ignoreFile,
      FileChoice.history,
      FileChoice.stash,
    ],
  ),
);

enum SheetChoice { back, words, split, tree, close, open, discard }

/// The menu for all files. [drawn] says how the lines are drawn, when that has
/// no buttons of its own.
Future<SheetChoice?> showSheetMenu(
  BuildContext anchor, {
  required bool canBringBack,
  required bool canDiscard,
  ({bool words, bool split, bool tree})? drawn,
}) => AppContextMenu.showFor(
  anchor,
  entries: [
    AppMenuItem(
      value: SheetChoice.back,
      label: 'Bring all back',
      icon: Icons.undo,
      enabled: canBringBack,
    ),
    if (drawn != null) ...[
      const AppMenuDivider(),
      AppMenuItem(
        value: SheetChoice.words,
        label: 'Mark changed words',
        icon: Icons.text_fields,
        selected: drawn.words,
      ),
      AppMenuItem(
        value: SheetChoice.split,
        label: 'Side by side',
        icon: Icons.vertical_split,
        selected: drawn.split,
      ),
      AppMenuItem(
        value: SheetChoice.tree,
        label: 'Files in their folders',
        icon: Icons.account_tree_outlined,
        selected: drawn.tree,
      ),
    ],
    const AppMenuDivider(),
    const AppMenuItem(
      value: SheetChoice.close,
      label: 'Close all files',
      icon: Icons.unfold_less,
    ),
    const AppMenuItem(
      value: SheetChoice.open,
      label: 'Open all files',
      icon: Icons.unfold_more,
    ),
    const AppMenuDivider(),
    AppMenuItem(
      value: SheetChoice.discard,
      label: 'Discard all…',
      icon: Icons.delete_outline,
      danger: true,
      enabled: canDiscard,
    ),
  ],
);
