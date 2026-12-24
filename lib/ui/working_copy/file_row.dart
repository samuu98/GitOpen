import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/hunk_row.dart';
import 'package:gitopen/ui/working_copy/state_badge.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

String _workingStateLabel(WorkingFileState state) {
  return switch (state) {
    WorkingFileState.added => 'added',
    WorkingFileState.modified => 'modified',
    WorkingFileState.deleted => 'deleted',
    WorkingFileState.renamed => 'renamed',
    WorkingFileState.untracked => 'untracked',
    WorkingFileState.conflicted => 'conflicted',
    WorkingFileState.ignored => 'ignored',
    WorkingFileState.unmodified => 'unmodified',
  };
}

// ---------------------------------------------------------------------------

/// A file row. Clicking the row selects the file (shows its diff in the
/// preview pane). The checkbox icon toggles stage/unstage. The chevron
/// expands hunk-level staging.
class FileRow extends ConsumerStatefulWidget {
  const FileRow({
    required this.repo,
    required this.entry,
    required this.isStaged,
    this.displayName,
    this.indent = 0,
    super.key,
  });
  final RepoLocation repo;
  final WorkingFileEntry entry;
  final bool isStaged;

  /// Text shown for the file (tree mode shows the leaf name); defaults to
  /// the full path. Semantics keep the full path either way.
  final String? displayName;

  /// Extra left padding for tree indentation.
  final double indent;

  @override
  ConsumerState<FileRow> createState() => _FileRowState();
}

class _FileRowState extends ConsumerState<FileRow> {
  bool _expanded = false;
  bool _hover = false;
  bool _acting = false;
  FileDiff? _selectionDiff;
  final Set<int> _checkedHunks = {};
  final Map<int, Set<int>> _checkedLines = {};
  late final FileRowActions _actions = FileRowActions(ref);

  Future<void> _runAction(Future<void> Function() action) async {
    if (_acting) return;
    setState(() => _acting = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() {
          _acting = false;
          _clearSelection();
        });
      }
    }
  }

  bool get _hasCheckedLines =>
      _checkedLines.values.any((selected) => selected.isNotEmpty);

  void _clearSelection() {
    _checkedHunks.clear();
    _checkedLines.clear();
  }

  @override
  void didUpdateWidget(FileRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.repo != oldWidget.repo ||
        widget.entry.path != oldWidget.entry.path ||
        widget.isStaged != oldWidget.isStaged) {
      _clearSelection();
    }
  }

  void _toggleExpanded() {
    if (!_expanded) {
      ref.read(selectedFileProvider.notifier).state = (
        path: widget.entry.path,
        staged: widget.isStaged,
      );
    }
    setState(() {
      _expanded = !_expanded;
      if (!_expanded) _clearSelection();
    });
  }

  Future<void> _discard() => _runAction(
    () => _actions.discardFile(context, widget.repo, widget.entry),
  );

  Future<void> _showContextMenu(Offset globalPos) async {
    final entry = widget.entry;
    final isStaged = widget.isStaged;
    final isUntracked = entry.workingTreeState == WorkingFileState.untracked;
    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPos,
      entries: [
        AppMenuItem(
          value: 'toggle',
          label: isStaged ? 'Unstage' : 'Stage',
          icon: isStaged
              ? Icons.remove_circle_outline
              : Icons.add_circle_outline,
        ),
        const AppMenuDivider<String>(),
        const AppMenuItem(
          value: 'stash_file',
          label: 'Stash file…',
          icon: Icons.inventory_outlined,
        ),
        const AppMenuItem(
          value: 'history',
          label: 'File history',
          icon: Icons.history,
        ),
        if (!isStaged) ...[
          const AppMenuDivider<String>(),
          AppMenuItem(
            value: 'discard',
            label: isUntracked ? 'Delete file' : 'Discard changes',
            icon: Icons.delete_outline,
            danger: true,
          ),
        ],
      ],
    );
    if (selected == null || !mounted) return;
    switch (selected) {
      case 'toggle':
        await _toggleStage();
      case 'stash_file':
        await _stashFile();
      case 'history':
        openFileHistory(
          ref,
          widget.repo,
          entry.path,
          committedPath: entry.oldPath,
        );
      case 'discard':
        await _discard();
    }
  }

  void _toggleHunk(int index) {
    setState(() {
      if (_checkedHunks.contains(index)) {
        _checkedHunks.remove(index);
      } else {
        _checkedHunks.add(index);
      }
      _checkedLines.remove(index);
    });
  }

  void _toggleLine(int hunkIndex, int lineIndex) {
    setState(() {
      _checkedHunks.remove(hunkIndex);
      final selected = _checkedLines.putIfAbsent(hunkIndex, () => <int>{});
      if (!selected.add(lineIndex)) {
        selected.remove(lineIndex);
      }
      if (selected.isEmpty) _checkedLines.remove(hunkIndex);
    });
  }

  Future<void> _toggleStage() => _runAction(() async {
    await _actions.toggleStage(
      context,
      widget.repo,
      widget.entry,
      isStaged: widget.isStaged,
    );
  });

  Future<void> _stashFile() => _runAction(
    () => _actions.stash(context, widget.repo, widget.entry),
  );

  Future<void> _applySelection(
    FileDiff shown,
    PatchAction action, {
    int? hunkIndex,
  }) {
    if (shown != _selectionDiff) return Future.value();
    final selected = <DiffLine>{
      for (final i in hunkIndex == null ? _checkedHunks : {hunkIndex})
        ...shown.hunks[i].lines.where(
          (line) => line.kind != DiffLineKind.context,
        ),
      if (hunkIndex == null)
        for (final entry in _checkedLines.entries)
          for (final i in entry.value) shown.hunks[entry.key].lines[i],
    };
    return _runAction(
      () => _actions.applySelection(
        context,
        widget.repo,
        shown,
        selected,
        action,
        byLines: _hasCheckedLines,
        inline: hunkIndex != null,
      ),
    );
  }

  WorkingFileState get _state => widget.isStaged
      ? widget.entry.indexState
      : widget.entry.workingTreeState;

  bool get _canExpand => widget.isStaged
      ? _state != WorkingFileState.unmodified
      : _state != WorkingFileState.untracked &&
            _state != WorkingFileState.ignored;

  @override
  Widget build(BuildContext context) {
    final diff = _expanded && _canExpand
        ? ref.watch(
            widget.isStaged
                ? stagedFileDiffProvider((widget.repo, widget.entry.path))
                : unstagedFileDiffProvider((widget.repo, widget.entry.path)),
          )
        : null;
    final shown =
        _state == WorkingFileState.modified && !(diff?.hasError ?? false)
        ? diff?.value
        : null;
    if (_selectionDiff != shown) {
      _selectionDiff = shown;
      _clearSelection();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFileRowHeader(diff?.isLoading ?? false),
        if (diff != null) _buildHunkSection(diff),
      ],
    );
  }

  Widget _buildFileRowHeader(bool diffLoading) {
    final palette = AppPalette.of(context);
    final sel = ref.watch(selectedFileProvider);
    final isSelected =
        sel != null &&
        sel.path == widget.entry.path &&
        sel.staged == widget.isStaged;
    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '${widget.isStaged ? 'Staged' : 'Unstaged'} '
          '${_workingStateLabel(_state)} file ${widget.entry.path}',
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AppAnimatedRow(
          selected: isSelected,
          onSecondaryTapDown: _acting
              ? null
              : (details) => _showContextMenu(details.globalPosition),
          onTap: () {
            ref.read(selectedFileProvider.notifier).state = (
              path: widget.entry.path,
              staged: widget.isStaged,
            );
          },
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              if (_acting) const LinearProgressIndicator(minHeight: 2),
              Padding(
                padding: EdgeInsets.only(
                  left: 12 + widget.indent,
                  right: 12,
                  top: 4,
                  bottom: 4,
                ),
                child: Row(
                  children: [
                    if (_canExpand)
                      AppIconButton(
                        icon: _expanded
                            ? Icons.expand_more
                            : Icons.chevron_right,
                        tooltip: _expanded ? 'Collapse hunks' : 'Expand hunks',
                        onPressed: _acting ? null : _toggleExpanded,
                        size: 20,
                        iconSize: 14,
                      )
                    else
                      const SizedBox(width: 18),
                    AppIconButton(
                      icon: widget.isStaged
                          ? Icons.check_box
                          : Icons.check_box_outline_blank,
                      tooltip: widget.isStaged ? 'Unstage file' : 'Stage file',
                      onPressed: _acting ? null : _toggleStage,
                      size: 20,
                      iconSize: 14,
                    ),
                    const SizedBox(width: 6),
                    StateBadge(state: _state),
                    const SizedBox(width: 8),
                    Expanded(
                      // Full path on hover — the row ellipsizes long names and
                      // the panel may be too narrow to show them otherwise.
                      child: Tooltip(
                        message: widget.entry.path,
                        waitDuration: const Duration(milliseconds: 500),
                        child: Text(
                          widget.displayName ?? widget.entry.path,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.fg0,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ),
                    if ((_checkedHunks.isNotEmpty || _hasCheckedLines) &&
                        _selectionDiff != null)
                      _buildSelectionActions(_selectionDiff!, diffLoading),
                    if (!widget.isStaged &&
                        _hover &&
                        _checkedHunks.isEmpty &&
                        !_hasCheckedLines)
                      DiscardIconButton(
                        isSelected: isSelected,
                        onPressed: _acting ? null : _discard,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionActions(FileDiff shown, bool loading) {
    final selection = _hasCheckedLines ? 'lines' : 'hunks';
    final actions = widget.isStaged
        ? const [PatchAction.unstage]
        : const [PatchAction.stage, PatchAction.stash, PatchAction.discard];
    return Flexible(
      flex: 3,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final action in actions)
              _selectionButton(
                label: '${action.label} selected $selection',
                danger: action == PatchAction.discard,
                onPressed: _acting || loading
                    ? null
                    : () => _applySelection(shown, action),
              ),
          ],
        ),
      ),
    );
  }

  Widget _selectionButton({
    required String label,
    required VoidCallback? onPressed,
    bool danger = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: AppButton(
        label: label,
        onPressed: onPressed,
        compact: true,
        kind: danger ? AppButtonKind.danger : AppButtonKind.secondary,
      ),
    );
  }

  Widget _buildHunkSection(AsyncValue<FileDiff?> diffAsync) {
    return diffAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.only(left: 32, top: 4, bottom: 4),
        child: SizedBox(
          height: 16,
          width: 16,
          child: CircularProgressIndicator(strokeWidth: 1.5),
        ),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.only(left: 32, top: 2, bottom: 2),
        child: Text(
          'Diff error: $e',
          style: TextStyle(
            color: AppPalette.of(context).accentErr,
            fontSize: 11,
          ),
        ),
      ),
      data: (fileDiff) {
        if (fileDiff == null || fileDiff.isBinary || fileDiff.hunks.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, hunk) in fileDiff.hunks.indexed)
              HunkRow(
                hunk: hunk,
                pending: _acting || diffAsync.isLoading,
                selectable:
                    _state == WorkingFileState.modified &&
                    canSelectPatch(fileDiff) &&
                    canSelectHunk(hunk),
                index: i,
                staged: widget.isStaged,
                isChecked: _checkedHunks.contains(i),
                onToggle: () => _toggleHunk(i),
                selectedLines: _checkedLines[i] ?? const <int>{},
                onToggleLine: (lineIndex) => _toggleLine(i, lineIndex),
                onAction: () => _applySelection(
                  fileDiff,
                  widget.isStaged ? PatchAction.unstage : PatchAction.discard,
                  hunkIndex: i,
                ),
                onStash: widget.isStaged
                    ? null
                    : () => _applySelection(
                        fileDiff,
                        PatchAction.stash,
                        hunkIndex: i,
                      ),
              ),
          ],
        );
      },
    );
  }
}
