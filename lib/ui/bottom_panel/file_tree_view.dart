import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/files/path_tree.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/file_list_mode_toggle.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final _fileTreeProvider = FutureProvider.family
    .autoDispose<List<FileTreeEntry>, ({RepoLocation repo, CommitSha sha})>((
      ref,
      key,
    ) async {
      final git = ref.watch(gitReadOperationsProvider);
      return git.getFileTree(key.repo, key.sha, '', recursive: true);
    });

/// The commit's full file listing, rendered as a collapsible folder tree or
/// a flat full-path list depending on the shared `fileListsAsTree` setting.
class FileTreeViewWidget extends ConsumerStatefulWidget {
  const FileTreeViewWidget({required this.repo, required this.sha, super.key});
  final RepoLocation repo;
  final CommitSha sha;

  @override
  ConsumerState<FileTreeViewWidget> createState() => _FileTreeViewWidgetState();
}

class _FileTreeViewWidgetState extends ConsumerState<FileTreeViewWidget> {
  final Set<String> _collapsed = {};

  /// What the rows below were made from; the tree is folded once for it.
  List<FileTreeEntry>? _entries;
  bool? _asTree;
  List<PathTreeNode<FileTreeEntry>> _tree = const [];
  List<_TreeRow> _rows = const [];

  void _follow(List<FileTreeEntry> entries, {required bool asTree}) {
    if (identical(entries, _entries) && asTree == _asTree) return;
    _entries = entries;
    _asTree = asTree;
    if (asTree) {
      _tree = buildFileTree(entries, (e) => e.fullPath);
      _flatten();
      return;
    }
    final sorted = [
      for (final e in entries) (key: e.fullPath.toLowerCase(), entry: e),
    ]..sort((a, b) => a.key.compareTo(b.key));
    _rows = [
      for (final (key: _, :entry) in sorted)
        (
          node: PathTreeNode(
            name: entry.fullPath,
            path: entry.fullPath,
            item: entry,
          ),
          depth: 0,
        ),
    ];
  }

  /// Lists the rows of the open folders.
  void _flatten() {
    final rows = <_TreeRow>[];
    void add(List<PathTreeNode<FileTreeEntry>> nodes, int depth) {
      for (final node in nodes) {
        rows.add((node: node, depth: depth));
        if (node.isDirectory && !_collapsed.contains(node.path)) {
          add(node.children, depth + 1);
        }
      }
    }

    add(_tree, 0);
    _rows = rows;
  }

  void _toggle(String path) => setState(() {
    if (!_collapsed.add(path)) _collapsed.remove(path);
    _flatten();
  });

  @override
  Widget build(BuildContext context) {
    final asTree = ref.watch(
      appSettingsProvider.select((s) => s.fileListsAsTree),
    );
    final async = ref.watch(
      _fileTreeProvider((repo: widget.repo, sha: widget.sha)),
    );
    return SkeletonHandoff(
      skeleton: const SkeletonList(
        rowHeight: 10,
        gap: 14,
        padding: EdgeInsets.fromLTRB(8, 40, 8, 0),
      ),
      child: async.when(
        loading: () => null,
        error: (e, _) => AppErrorState(
          message: 'Failed to load file tree',
          detail: '$e',
          onRetry: () => ref.invalidate(
            _fileTreeProvider((repo: widget.repo, sha: widget.sha)),
          ),
        ),
        data: (entries) {
          if (entries.isEmpty) {
            return const AppEmptyState(
              icon: Icons.folder_outlined,
              title: 'No files in this commit',
            );
          }
          _follow(entries, asTree: asTree);
          return CustomScrollView(
            slivers: [
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [FileListModeToggle()],
                  ),
                ),
              ),
              SliverPrototypeExtentList.builder(
                prototypeItem: _row(_rows.first),
                itemCount: _rows.length,
                itemBuilder: (context, i) => _row(_rows[i]),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _row(_TreeRow row) {
    final (:node, :depth) = row;
    final item = node.item;
    if (item != null) {
      return _FileRow(
        key: ValueKey(node.path),
        repo: widget.repo,
        sha: widget.sha,
        entry: item,
        label: node.name,
        indent: depth * 14.0,
      );
    }
    return _FolderRow(
      key: ValueKey(node.path),
      name: node.name,
      depth: depth,
      collapsed: _collapsed.contains(node.path),
      onTap: () => _toggle(node.path),
    );
  }
}

typedef _TreeRow = ({PathTreeNode<FileTreeEntry> node, int depth});

class _FolderRow extends StatelessWidget {
  const _FolderRow({
    required this.name,
    required this.depth,
    required this.collapsed,
    required this.onTap,
    super.key,
  });
  final String name;
  final int depth;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.only(
          left: 8 + depth * 14.0,
          right: 8,
          top: 3,
          bottom: 3,
        ),
        child: Row(
          children: [
            Icon(
              collapsed ? Icons.chevron_right : Icons.expand_more,
              size: 14,
              color: palette.fg3,
            ),
            SizedBox(width: spacing.xxs),
            Icon(Icons.folder_outlined, size: 15, color: palette.accentTag),
            SizedBox(width: spacing.sm),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.fg2,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A single file row (blob/symlink/submodule — the recursive listing has no
/// tree rows). Exposes a "File history" affordance (hover icon +
/// right-click menu).
class _FileRow extends ConsumerStatefulWidget {
  const _FileRow({
    required this.repo,
    required this.sha,
    required this.entry,
    required this.label,
    this.indent = 0,
    super.key,
  });
  final RepoLocation repo;
  final CommitSha sha;
  final FileTreeEntry entry;
  final String label;
  final double indent;

  @override
  ConsumerState<_FileRow> createState() => _FileRowState();
}

class _FileRowState extends ConsumerState<_FileRow> {
  bool _hover = false;

  void _openHistory() => openFileHistory(
    ref,
    widget.repo,
    widget.entry.fullPath,
    at: widget.sha,
  );

  Future<void> _showMenu(Offset globalPosition) async {
    final selected = await AppContextMenu.show<String>(
      context,
      globalPosition: globalPosition,
      entries: const [
        AppMenuItem(
          value: 'history',
          label: 'File history',
          icon: Icons.history,
        ),
      ],
    );
    if (selected == 'history' && mounted) _openHistory();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final e = widget.entry;
    final icon = e.kind == FileTreeKind.submodule
        ? Icons.developer_board_outlined
        : e.kind == FileTreeKind.symlink
        ? Icons.link_outlined
        : Icons.insert_drive_file_outlined;

    final row = Padding(
      padding: EdgeInsets.only(
        left: 8 + widget.indent,
        right: 8,
        top: 3,
        bottom: 3,
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: palette.fg2),
          SizedBox(width: spacing.sm),
          Expanded(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: palette.fg0, fontSize: 12.5),
            ),
          ),
          if (_hover)
            _HistoryButton(onPressed: _openHistory)
          else if (e.sizeBytes != null)
            Text(
              formatBytes(e.sizeBytes!),
              style: TextStyle(
                color: palette.fg2,
                fontSize: 11,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AppInteractiveSurface(
        onTap: null,
        onSecondaryTapDown: (d) => _showMenu(d.globalPosition),
        semanticLabel: e.fullPath,
        hoverColor: palette.bg3,
        alignment: null,
        borderWidth: 0,
        child: (context, visual) => row,
      ),
    );
  }
}

class _HistoryButton extends StatelessWidget {
  const _HistoryButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return AppIconButton(
      icon: Icons.history,
      tooltip: 'File history',
      size: 16,
      iconSize: AppSpacing.of(context).compactIconSize,
      onPressed: onPressed,
    );
  }
}
