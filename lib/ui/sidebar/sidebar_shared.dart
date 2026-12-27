import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

/// Left-indent scheme for the sidebar tree, centralized so section headers,
/// tree nodes, flat rows and empty hints stay aligned. These literals used to
/// live independently in each section file and drifted out of sync twice
/// (the section header ending up *more* indented than its own children).
///
/// The hierarchy is a bullet-list: at every level, each row's leading glyph
/// (a folder chevron, a leaf branch's marker, or a flat row's icon) sits in the
/// same column, and each nesting level adds one [kSidebarIndentStep].
///
/// - [kSidebarChevronIndent]: x of a SECTION HEADER's chevron.
/// - [kSidebarIndentStep]: extra indent per nesting level.
/// - [kSidebarRowGlyphIndent]: glyph column of a row *inside* a section — one
///   step in from its header, because the rows are the header's children. A
///   branch nested in a folder is one step further again.
/// - [kSidebarLabelIndent]: x of a level-1 row's *label*, i.e. just past its
///   glyph column.
/// - [kSidebarRowIndent]: rows with NO leading glyph (tags, stashes,
///   submodules) and empty hints. They are padded straight to the label
///   column — padding them to the glyph column instead is what left
///   "No submodules" sticking out to the left of every other label.
const double kSidebarChevronIndent = 14;
const double kSidebarIndentStep = 14;

/// Width reserved for a row's leading glyph (chevron / current-checkout tick)
/// and the gap between it and the label.
const double kSidebarGlyphColumnWidth = 14;
const double kSidebarGlyphGap = 4;

const double kSidebarRowGlyphIndent =
    kSidebarChevronIndent + kSidebarIndentStep;
const double kSidebarLabelIndent =
    kSidebarRowGlyphIndent + kSidebarGlyphColumnWidth + kSidebarGlyphGap;
const double kSidebarRowIndent = kSidebarLabelIndent;

/// Whether the section or folder [key] of the drawer is open.
bool isDrawerItemOpen(WidgetRef ref, String key, {bool atFirst = true}) =>
    ref.watch(drawerToggledProvider.select((s) => s.contains(key))) != atFirst;

void toggleDrawerItem(WidgetRef ref, String key) => ref
    .read(drawerToggledProvider.notifier)
    .update((s) => s.contains(key) ? ({...s}..remove(key)) : {...s, key});

/// Lazily built rows of one kind: a section can have thousands.
class SidebarRows extends StatelessWidget {
  const SidebarRows({required this.count, required this.row, super.key});

  final int count;
  final Widget Function(BuildContext context, int index) row;

  @override
  Widget build(BuildContext context) => SliverFixedExtentList.builder(
    itemExtent: AppSpacing.of(context).listRowHeight,
    itemCount: count,
    itemBuilder: row,
  );
}

/// Shared density and interaction for section headers and sidebar rows.
class SidebarRowSurface extends StatelessWidget {
  const SidebarRowSurface({
    required this.child,
    required this.onTap,
    super.key,
    this.onSecondaryTapDown,
    this.onDoubleTap,
    this.tooltip,
    this.semanticLabel,
    this.selected = false,
    this.padding,
    this.focusNode,
  });

  final Widget child;
  final VoidCallback? onTap;
  final Future<void> Function(TapDownDetails)? onSecondaryTapDown;

  /// A row's own double-click action (checkout). Null ignores double clicks —
  /// what a row does while its action, or a checkout, is already running.
  final VoidCallback? onDoubleTap;
  final String? tooltip;
  final String? semanticLabel;
  final bool selected;
  final EdgeInsetsGeometry? padding;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final surface = AppInteractiveSurface(
      onTap: onTap,
      onSecondaryTapDown: onSecondaryTapDown,
      tooltip: tooltip,
      semanticLabel: semanticLabel,
      selected: selected,
      height: AppSpacing.of(context).listRowHeight,
      padding: padding,
      focusNode: focusNode,
      focusOnTap: true,
      child: (context, visual) => child,
    );
    // Always wrapped, so toggling the callback keeps the element tree (and
    // the surface's hover/focus state) stable; a null callback is inert.
    return GestureDetector(onDoubleTap: onDoubleTap, child: surface);
  }
}

/// Another repository can take the row away while the folder answers.
Future<void> openSidebarWorkspace(
  WidgetRef ref,
  String path, {
  required String label,
}) async {
  final manager = ref.read(workspaceManagerProvider.notifier);
  final active = ref.read(activeWorkspaceIdProvider.notifier);
  final awaited = askForRepository(
    ProviderScope.containerOf(ref.context, listen: false),
  );
  final ops = ref.read(operationsProvider.notifier);
  final opId = ops.start(OpKind.other, label);
  try {
    final workspace = await manager.open(path);
    if (awaited()) active.state = workspace.location.id;
    ops.finishSuccess(opId);
  } on Object catch (error) {
    ops.finishFailure(opId, '$error');
  }
}

/// Selects [sha] in the graph and asks the graph panel to scroll it into
/// view. Also switches the main view back to the graph if the user is
/// currently looking at the working-copy changes.
void revealCommit(WidgetRef ref, RepoLocation repo, CommitSha sha) {
  final active = ref.read(activeWorkspaceIdProvider);
  if (active != null && active != repo.id) return;
  ref.read(mainViewProvider.notifier).state = MainView.graph;
  ref.read(selectedCommitShaProvider.notifier).state = sha;
  ref.read(scrollRequestProvider.notifier).show(repo.id, sha);
}

/// Everything the sidebar renders for one repository, loaded in one shot so
/// the panel appears atomically.
class SidebarData {
  SidebarData(
    this.branches,
    this.tags,
    this.remotes,
    this.stashes,
    this.submodules,
    this.worktrees, {
    this.remotesCut = false,
  });
  final List<Branch> branches;
  final List<Tag> tags;
  final List<Remote> remotes;
  final List<Stash> stashes;
  final List<Submodule> submodules;
  final List<Worktree> worktrees;

  /// Whether the time ran out before all the server branches were read.
  final bool remotesCut;

  /// What has [text] in its name, or everything when it is empty. The remotes
  /// left keep only their matching branches, unless their own name matches.
  SidebarData matching(String text) {
    final wanted = text.trim().toLowerCase();
    if (wanted.isEmpty) return this;
    bool has(String name) => name.toLowerCase().contains(wanted);
    return SidebarData(
      branches.where((b) => has(b.name)).toList(),
      tags.where((t) => has(t.name)).toList(),
      [
        for (final r in remotes)
          if (has(r.name))
            r
          else if (r.branches.any((b) => has(b.name)))
            Remote(
              name: r.name,
              url: r.url,
              branches: r.branches.where((b) => has(b.name)).toList(),
            ),
      ],
      stashes.where((s) => has('stash@{${s.index}} ${s.message}')).toList(),
      submodules.where((s) => has(s.path)).toList(),
      worktrees.where((w) => has('${w.path} ${w.branch ?? ''}')).toList(),
      remotesCut: remotesCut,
    );
  }
}

final sidebarDataProvider = FutureProvider.family<SidebarData, RepoLocation>((
  ref,
  repo,
) async {
  final logger = ref.read(loggerProvider);
  final git = ref.watch(gitReadOperationsProvider);
  logger.i('sidebar: loading all sections for ${repo.displayName}');
  final remoteBranches = ref.watch(remoteBranchesProvider(repo).future);
  // Run the six loads concurrently; the panel still appears atomically once
  // the slowest completes.
  final (branches, tags, remotes, stashes, submodules, worktrees) = await (
    ref.watch(branchesProvider(repo).future),
    git.getTags(repo),
    git.getRemotes(repo, branches: remoteBranches),
    git.getStashes(repo),
    git.getSubmodules(repo),
    git.getWorktrees(repo),
  ).wait;
  logger.i(
    'sidebar: ${branches.length} branches, ${tags.length} tags, '
    '${remotes.length} remotes, ${stashes.length} stashes, '
    '${submodules.length} submodules, ${worktrees.length} worktrees',
  );
  return SidebarData(
    branches,
    tags,
    remotes,
    stashes,
    submodules,
    worktrees,
    remotesCut: await remoteBranches is CutBranches,
  );
});
