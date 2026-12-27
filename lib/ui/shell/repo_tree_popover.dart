import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repo_tree_node.dart';
import 'package:gitopen/domain/repositories/folder_id.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/dialogs/clone_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/repositories/missing_folder.dart';
import 'package:gitopen/ui/repositories/no_history_dialog.dart';
import 'package:gitopen/ui/repositories/repos_folder.dart';
import 'package:gitopen/ui/shell/repo_tree_drag.dart';
import 'package:gitopen/ui/shell/repo_tree_row.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// One rendered line of the (possibly collapsed) tree: a node, its [depth],
/// and where it sits among its siblings ([parentId] + [indexInParent]) so a
/// drop can be turned into a `moveRepo`/`moveFolder` call.
class VisibleRow {
  const VisibleRow({
    required this.node,
    required this.depth,
    required this.parentId,
    required this.indexInParent,
  });
  final RepoTreeNode node;
  final int depth;
  final FolderId? parentId;
  final int indexInParent;
}

/// Pre-order walk of the tree, skipping the descendants of collapsed folders.
List<VisibleRow> flattenVisible(List<RepoTreeNode> roots) {
  final out = <VisibleRow>[];
  void walk(List<RepoTreeNode> nodes, int depth, FolderId? parentId) {
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      out.add(
        VisibleRow(
          node: n,
          depth: depth,
          parentId: parentId,
          indexInParent: i,
        ),
      );
      if (n is FolderNode && !n.folder.collapsed) {
        walk(n.children, depth + 1, n.folder.id);
      }
    }
  }

  walk(roots, 0, null);
  return out;
}

/// The dropdown body: a scrollable folder/repo tree plus footer actions.
class RepoTreePopover extends ConsumerStatefulWidget {
  const RepoTreePopover({required this.onDismiss, super.key});
  final VoidCallback onDismiss;

  @override
  ConsumerState<RepoTreePopover> createState() => _RepoTreePopoverState();
}

class _RepoTreePopoverState extends ConsumerState<RepoTreePopover> {
  final TextEditingController _newFolder = TextEditingController();
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'repositories');
  final FocusNode? _before = FocusManager.instance.primaryFocus;
  final GlobalKey _active = GlobalKey();
  bool _addingFolder = false;

  @override
  void initState() {
    super.initState();
    // The row that starts with the keys may be far down a long list.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_active.currentContext case final row?) {
        unawaited(Scrollable.ensureVisible(row, alignment: 0.5));
      }
    });
  }

  @override
  void deactivate() {
    if (_scope.hasFocus && _before?.context != null) _before!.requestFocus();
    super.deactivate();
  }

  @override
  void dispose() {
    _scope.dispose();
    _newFolder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final tree = ref.watch(repoOrganizerProvider);
    final activeId = ref.watch(activeWorkspaceIdProvider);
    final rows = flattenVisible(tree);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onDismiss,
      },
      child: FocusScope(
        node: _scope,
        autofocus: true,
        child: Material(
          color: Colors.transparent,
          child: Container(
            width: 340,
            constraints: const BoxConstraints(maxHeight: 480),
            decoration: BoxDecoration(
              color: palette.bg2,
              border: Border.all(color: palette.border),
              borderRadius: AppRadii.of(context).panelRadius,
              boxShadow: [
                BoxShadow(
                  color: palette.shadow,
                  blurRadius: 8,
                  spreadRadius: 1,
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _action(
                  palette,
                  Icons.table_rows_outlined,
                  'All repositories',
                  () {
                    showView(ref, MainView.repositories);
                    widget.onDismiss();
                  },
                ),
                Divider(height: 1, color: palette.border),
                Flexible(
                  child: rows.isEmpty
                      ? _empty(palette)
                      // All built, so that the open one can take the focus
                      // wherever it is.
                      : SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            children: [
                              for (final row in rows)
                                _draggableRow(row, activeId),
                            ],
                          ),
                        ),
                ),
                Divider(height: 1, color: palette.border),
                if (_addingFolder) _newFolderField(palette),
                _footer(palette),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Key _keyOf(VisibleRow row) => switch (row.node) {
    FolderNode(:final folder) => ValueKey('folder ${folder.id.value}'),
    RepoNode(:final location) => ValueKey('repo ${location.id.value}'),
  };

  Widget _rowFor(VisibleRow row, RepoId? activeId) {
    final node = row.node;
    if (node is FolderNode) {
      return FolderRow(
        folder: node.folder,
        depth: row.depth,
        onRemove: () => _removeFolder(node.folder.id, node.folder.name),
      );
    }
    node as RepoNode;
    final isActive = node.location.id == activeId;
    return RepoRow(
      key: isActive ? _active : null,
      location: node.location,
      depth: row.depth,
      isActive: isActive,
      onSelect: () => _selectRepo(node.location),
      onRemove: () => _removeRepo(node.location.id, node.location.displayName),
    );
  }

  void _selectRepo(RepoLocation location) {
    unawaited(
      openKnownRepository(
        ref,
        location,
        // The page of all the repositories is not a view of the one chosen.
        show: ref.read(mainViewProvider) == MainView.repositories
            ? MainView.graph
            : null,
      ),
    );
    widget.onDismiss();
  }

  Widget _draggableRow(VisibleRow row, RepoId? activeId) {
    final node = row.node;
    final DragRef data;
    final String label;
    if (node is FolderNode) {
      data = FolderDragRef(node.folder.id);
      label = node.folder.name;
    } else {
      node as RepoNode;
      data = RepoDragRef(node.location.id);
      label = node.location.displayName;
    }
    return CallbackShortcuts(
      key: _keyOf(row),
      bindings: {
        for (final key in const [
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowLeft,
          LogicalKeyboardKey.arrowRight,
        ])
          SingleActivator(key, alt: true): () => _moveByKey(data, row, key),
      },
      child: DragTreeRow(
        dragData: data,
        label: label,
        isFolder: node is FolderNode,
        canAccept: (dragged) => !_sameNode(dragged, row),
        onDrop: (dragged, zone) => _handleDrop(dragged, row, zone),
        child: _rowFor(row, activeId),
      ),
    );
  }

  /// What dragging does, with Alt and the arrows: up and down among the
  /// siblings, right into the folder just above, left out of its folder.
  void _moveByKey(DragRef moved, VisibleRow row, LogicalKeyboardKey key) {
    final rows = flattenVisible(ref.read(repoOrganizerProvider));
    final at = row.indexInParent;
    switch (key) {
      case LogicalKeyboardKey.arrowUp:
        if (at > 0) _move(moved, atIndex: at - 1, toParent: row.parentId);
      case LogicalKeyboardKey.arrowDown:
        _move(moved, atIndex: at + 1, toParent: row.parentId);
      case LogicalKeyboardKey.arrowRight:
        final above = rows.firstWhereOrNull(
          (r) => r.parentId == row.parentId && r.indexInParent == at - 1,
        );
        if (above?.node case FolderNode(:final folder)) {
          _move(moved, atIndex: 1 << 20, toParent: folder.id);
        }
      case LogicalKeyboardKey.arrowLeft:
        final parent = rows.firstWhereOrNull(
          (r) => switch (r.node) {
            FolderNode(:final folder) => folder.id == row.parentId,
            RepoNode() => false,
          },
        );
        if (parent != null) {
          _move(
            moved,
            atIndex: parent.indexInParent + 1,
            toParent: parent.parentId,
          );
        }
    }
  }

  void _handleDrop(DragRef dragged, VisibleRow target, DropZone zone) {
    final rows = flattenVisible(ref.read(repoOrganizerProvider));
    final targetNode = target.node;
    final FolderId? destParent;
    final int atIndex;
    if (zone == DropZone.into && targetNode is FolderNode) {
      destParent = targetNode.folder.id;
      atIndex = 1 << 20; // append; the store clamps to the child count
    } else {
      destParent = target.parentId;
      final raw = resolveDropIndex(
        hoveredIndex: target.indexInParent,
        isTopHalf: zone == DropZone.before,
      );
      final moved = _findRow(rows, dragged);
      atIndex = (moved != null && moved.parentId == destParent)
          ? adjustForSameParent(rawIndex: raw, movedIndex: moved.indexInParent)
          : raw;
    }
    _move(dragged, atIndex: atIndex, toParent: destParent);
  }

  void _move(DragRef moved, {required int atIndex, FolderId? toParent}) {
    final organizer = ref.read(repoOrganizerProvider.notifier);
    switch (moved) {
      case RepoDragRef(:final id):
        unawaited(organizer.moveRepo(id, atIndex: atIndex, toParent: toParent));
      case FolderDragRef(:final id):
        unawaited(
          organizer.moveFolder(id, atIndex: atIndex, toParent: toParent),
        );
    }
  }

  VisibleRow? _findRow(List<VisibleRow> rows, DragRef dragged) {
    for (final r in rows) {
      if (_sameNode(dragged, r)) return r;
    }
    return null;
  }

  bool _sameNode(DragRef dragged, VisibleRow row) {
    final n = row.node;
    return (dragged is RepoDragRef &&
            n is RepoNode &&
            n.location.id == dragged.id) ||
        (dragged is FolderDragRef &&
            n is FolderNode &&
            n.folder.id == dragged.id);
  }

  Widget _empty(AppPalette palette) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    child: Text(
      'No repositories yet',
      style: AppTypography.of(context).body.copyWith(color: palette.fg2),
    ),
  );

  Widget _newFolderField(AppPalette palette) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
    child: TextField(
      controller: _newFolder,
      autofocus: true,
      style: AppTypography.of(context).body.copyWith(color: palette.fg0),
      decoration: InputDecoration(
        isDense: true,
        hintText: 'Folder name',
        hintStyle: AppTypography.of(
          context,
        ).body.copyWith(color: palette.fg2),
        border: const OutlineInputBorder(),
      ),
      onSubmitted: (_) => _confirmNewFolder(),
    ),
  );

  Widget _footer(AppPalette palette) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _action(palette, Icons.create_new_folder, 'New folder', () {
        setState(() => _addingFolder = !_addingFolder);
      }),
      _action(palette, Icons.folder_open, 'Open repository…', () {
        unawaited(openRepository(ref));
        widget.onDismiss();
      }),
      _action(palette, Icons.folder_copy, 'Open folder of repos…', () {
        unawaited(openReposFolder(ref));
        widget.onDismiss();
      }),
      _action(palette, Icons.download, 'Clone repository…', () async {
        // Dismissed only after the dialog closes, so that its context (this
        // popover) is still valid when it opens.
        final dismiss = widget.onDismiss;
        await cloneRepository(context, ref);
        dismiss();
      }),
    ],
  );

  Widget _action(
    AppPalette palette,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    return AppInteractiveSurface(
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      alignment: null,
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
      child: (context, _) => Row(
        children: [
          Icon(icon, size: 16, color: palette.fg2),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(context).body.copyWith(
                color: palette.fg0,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmNewFolder() async {
    final name = _newFolder.text.trim();
    if (name.isEmpty) {
      setState(() => _addingFolder = false);
      return;
    }
    await ref.read(repoOrganizerProvider.notifier).createFolder(name);
    _newFolder.clear();
    if (mounted) setState(() => _addingFolder = false);
  }

  Future<void> _removeRepo(RepoId id, String name) async {
    final ok = await ConfirmDialog.show(
      context,
      title: 'Remove repository?',
      body:
          "'$name' will be removed from GitOpen's list. Your files on disk "
          'are not touched.',
      confirmLabel: 'Remove',
      dangerous: true,
    );
    if (!ok || !mounted) return;
    final active = ref.read(activeWorkspaceIdProvider);
    await ref.read(workspaceManagerProvider.notifier).remove(id);
    await ref.read(repoOrganizerProvider.notifier).refresh();
    if (active == id) {
      final remaining = ref.read(workspaceManagerProvider);
      ref.read(activeWorkspaceIdProvider.notifier).state = remaining.isEmpty
          ? null
          : remaining.first.location.id;
    }
  }

  Future<void> _removeFolder(FolderId id, String name) async {
    final ok = await ConfirmDialog.show(
      context,
      title: 'Remove folder?',
      body:
          "The folder '$name' will be removed. Repositories and folders "
          'inside it move up to the level above; nothing is deleted from '
          'disk.',
      confirmLabel: 'Remove',
      dangerous: true,
    );
    if (!ok || !mounted) return;
    await ref.read(repoOrganizerProvider.notifier).removeFolder(id);
  }
}

/// A tree row that can be dragged and is itself a drop target. Reports the
/// drop [DropZone] (computed from the pointer's vertical position) to
/// [onDrop]; draws an insertion line / into-folder highlight while hovered.
class DragTreeRow extends StatefulWidget {
  const DragTreeRow({
    required this.dragData,
    required this.label,
    required this.isFolder,
    required this.canAccept,
    required this.onDrop,
    required this.child,
    super.key,
  });
  final DragRef dragData;
  final String label;
  final bool isFolder;
  final bool Function(DragRef dragged) canAccept;
  final void Function(DragRef dragged, DropZone zone) onDrop;
  final Widget child;

  @override
  State<DragTreeRow> createState() => _DragTreeRowState();
}

class _DragTreeRowState extends State<DragTreeRow> {
  DropZone? _zone;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Draggable<DragRef>(
      data: widget.dragData,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _feedback(palette),
      childWhenDragging: Opacity(opacity: 0.4, child: widget.child),
      child: DragTarget<DragRef>(
        onWillAcceptWithDetails: (d) => widget.canAccept(d.data),
        onMove: (d) => _updateZone(d.offset),
        onLeave: (_) => _clearZone(),
        onAcceptWithDetails: (d) {
          final zone = _zone ?? DropZone.after;
          _clearZone();
          widget.onDrop(d.data, zone);
        },
        builder: (context, candidate, rejected) =>
            _decorated(palette, active: candidate.isNotEmpty),
      ),
    );
  }

  void _updateZone(Offset globalPointer) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(globalPointer);
    final frac = (local.dy / box.size.height).clamp(0.0, 1.0);
    final z = zoneFor(fraction: frac, isFolder: widget.isFolder);
    if (z != _zone) setState(() => _zone = z);
  }

  void _clearZone() {
    if (_zone != null) setState(() => _zone = null);
  }

  Widget _decorated(AppPalette palette, {required bool active}) {
    final zone = active ? _zone : null;
    final line = BorderSide(color: palette.accentCurrent, width: 2);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: zone == DropZone.into
            ? palette.accentCurrent.withValues(alpha: 0.15)
            : null,
        border: Border(
          top: zone == DropZone.before ? line : BorderSide.none,
          bottom: zone == DropZone.after ? line : BorderSide.none,
        ),
      ),
      child: widget.child,
    );
  }

  Widget _feedback(AppPalette palette) {
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: palette.bg4,
          border: Border.all(color: palette.borderStrong),
          borderRadius: AppRadii.of(context).rowRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              widget.isFolder ? Icons.folder : Icons.folder_outlined,
              size: 14,
              color: palette.fg2,
            ),
            const SizedBox(width: 6),
            Text(
              widget.label,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg0),
            ),
          ],
        ),
      ),
    );
  }
}

// NOTE: the popover calls these and then goes away, which disposes its `ref`.
// So every provider/notifier must be read BEFORE the first await; using `ref`
// after the async gap would throw — and with no try/catch that error is
// swallowed, silently doing nothing (the repo never gets added).

/// Opens a repository of the list, on the view [show] or on the current one.
Future<void> openKnownRepository(
  WidgetRef ref,
  RepoLocation location, {
  MainView? show,
}) async {
  final manager = ref.read(workspaceManagerProvider.notifier);
  final activeNotifier = ref.read(activeWorkspaceIdProvider.notifier);
  final viewNotifier = ref.read(mainViewProvider.notifier);
  final window = Navigator.of(ref.context, rootNavigator: true).context;
  final awaited = askForRepository(ProviderScope.containerOf(ref.context));
  final ops = ref.read(operationsProvider.notifier);
  final opId = ops.start(OpKind.other, 'Open repository');
  try {
    final workspace = await manager.open(location.path);
    if (awaited()) {
      activeNotifier.state = workspace.location.id;
      if (show != null) viewNotifier.state = show;
    }
    ops
      ..tell(opId, label: 'Opened ${workspace.location.displayName}')
      ..hush(opId)
      ..finishSuccess(opId);
  } on Object catch (error) {
    final missing = folderMissing(error) && window.mounted && awaited();
    ops.finishFailure(opId, '$error', folder: location.path, quiet: missing);
    if (missing && window.mounted) await showMissingFolder(window, location);
  }
}

Future<void> openRepository(WidgetRef ref) async {
  final picker = ref.read(folderPickerProvider);
  final manager = ref.read(workspaceManagerProvider.notifier);
  final organizer = ref.read(repoOrganizerProvider.notifier);
  final activeNotifier = ref.read(activeWorkspaceIdProvider.notifier);
  final ops = ref.read(operationsProvider.notifier);
  final write = ref.read(gitWriteOperationsProvider);
  final container = ProviderScope.containerOf(ref.context);
  final window = Navigator.of(ref.context, rootNavigator: true).context;
  var path = await picker.pickFolder('Open repository');
  if (path == null) return;
  var start = false;
  var awaited = askForRepository(container);
  while (path != null) {
    final opId = ops.start(
      OpKind.other,
      start ? 'Initialize repository' : 'Open repository',
    );
    try {
      if (start) {
        final result = await write.initRepo(path);
        if (result case GitFailure(:final message)) throw StateError(message);
      }
      final ws = await manager.open(path);
      await organizer.refresh();
      if (awaited()) activeNotifier.state = ws.location.id;
      if (!start) ops.hush(opId);
      ops.finishSuccess(opId);
      return;
    } on Object catch (error) {
      final ask = lacksHistory(error);
      ops.finishFailure(opId, '$error', folder: path, quiet: ask);
      if (!ask || !window.mounted) return;
      final choice = await askFolderWithoutHistory(
        window,
        path: path,
        error: error,
      );
      start = choice is StartHere;
      switch (choice) {
        case null:
          return;
        case OpenFound(:final paths):
          return container.read(reposFolderProvider).open(paths);
        case AnotherFolder():
          path = await picker.pickFolder('Open repository');
        case OpenOuter(path: final outer):
          path = outer;
        case StartHere():
      }
      awaited = askForRepository(container);
    }
  }
}

Future<void> openReposFolder(WidgetRef ref) =>
    ref.read(reposFolderProvider).pick();

Future<void> cloneRepository(BuildContext context, WidgetRef ref) async {
  final organizer = ref.read(repoOrganizerProvider.notifier);
  await CloneDialog.show(context);
  await organizer.refresh();
}
