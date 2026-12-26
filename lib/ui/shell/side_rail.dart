import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/gliding_marker.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/shell/branch_drawer.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// Whether [repo] tracks anything with Git LFS, so its view has a place.
bool usesLfs(WidgetRef ref, RepoLocation repo) {
  final lfs = ref.watch(gitLfsStatusProvider(repo)).value;
  return lfs != null && (lfs.isRepoConfigured || lfs.hasAttributes);
}

bool isOnGitHub(WidgetRef ref, RepoLocation repo) =>
    ref.watch(githubSlugProvider(repo)).value != null;

typedef _Item = ({
  LineIcons icon,
  String label,

  /// The shortcut, by its name in the settings.
  String binding,
  bool selected,
  int count,

  /// Whether something waits there that has no number.
  bool news,

  /// The count or the news as a screen reader says it.
  String inWords,
  VoidCallback onTap,
});

extension on _Item {
  /// Opens and closes the drawer beside the current view, so it keeps a ground
  /// of its own while the marker stays on the view.
  bool get isToggle => icon == LineIcons.branches;
}

/// The column of the views, on the left of the window: one stop of the Tab
/// key, with the arrows moving inside it.
class SideRail extends ConsumerStatefulWidget {
  const SideRail({required this.repo, super.key});

  /// Null while no repository is open.
  final RepoLocation? repo;

  @override
  ConsumerState<SideRail> createState() => _SideRailState();
}

class _SideRailState extends ConsumerState<SideRail> {
  final Map<LineIcons, FocusNode> _nodes = {
    for (final icon in LineIcons.values)
      icon: FocusNode(debugLabel: 'rail ${icon.name}'),
  };

  /// Open pull requests by repository, where their list showed them after
  /// they were last counted.
  final Map<RepoId, int> _openPulls = {};

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// How many pull requests are open, 0 when that is not known. Follows their
  /// list too, without ever starting it.
  int _countPulls(RepoLocation repo) {
    ref.listen(githubOpenPullsProvider(repo), (_, next) {
      if (!next.isLoading) setState(() => _openPulls.remove(repo.id));
    });
    _followList(repo);
    final counted = ref.watch(githubOpenPullsProvider(repo));
    return _openPulls[repo.id] ??
        (counted.hasError ? null : counted.value) ??
        0;
  }

  void _followList(RepoLocation repo) {
    final slug = ref.watch(githubSlugProvider(repo)).value;
    if (slug == null) return;
    final profile = ref.watch(repoActiveProfileProvider(repo)).value;
    final token = githubTokenOf(profile?.spec);
    if (token == null) return;
    ref.listen(githubPullRequestsProvider((slug: slug, token: token)), (
      _,
      next,
    ) {
      final pulls = next.value;
      if (pulls != null) setState(() => _openPulls[repo.id] = pulls.length);
    }, weak: true);
  }

  List<_Item> _items() {
    final repo = widget.repo;
    final settingsOpen = ref.watch(settingsOpenProvider);
    final view = ref.watch(mainSectionProvider);
    final running = ref.watch(
      operationsProvider.select(
        (ops) => ops.where((o) => o.status == OperationStatus.running).length,
      ),
    );

    _Item viewItem(
      LineIcons icon,
      String label,
      MainView target,
      String binding, {
      int count = 0,
      String inWords = '',
    }) => (
      icon: icon,
      label: label,
      binding: binding,
      selected: !settingsOpen && view == target,
      count: count,
      news: false,
      inWords: inWords,
      onTap: () => showView(ref, target),
    );

    final activity = viewItem(
      LineIcons.activity,
      'Activity',
      MainView.activity,
      'viewActivity',
      count: running,
      inWords: '$running running',
    );
    final hasUpdate = ref.watch(
      updateControllerProvider.select((flow) => flow.update != null),
    );
    final settings = (
      icon: LineIcons.settings,
      label: 'Settings',
      binding: 'openSettings',
      selected: settingsOpen,
      count: 0,
      news: hasUpdate,
      inWords: 'update available',
      onTap: () => ref.read(settingsOpenProvider.notifier).state = true,
    );
    if (repo == null) {
      return [
        (
          icon: LineIcons.history,
          label: 'Welcome',
          binding: 'viewHistory',
          selected:
              !settingsOpen &&
              view != MainView.activity &&
              view != MainView.repositories,
          count: 0,
          news: false,
          inWords: '',
          onTap: () => showView(ref, MainView.graph),
        ),
        activity,
        settings,
      ];
    }

    // This provider, not the status behind it: the stash actions read it
    // whatever the view, and the file selected in Changes with it.
    ref.listen(selectedFileProvider, (_, _) {});
    final changed =
        ref.watch(workingCopyStatusProvider(repo)).value?.length ?? 0;
    final pulls = _countPulls(repo);
    final stashes =
        ref.watch(sidebarDataProvider(repo)).value?.stashes.length ?? 0;
    return [
      viewItem(LineIcons.history, 'History', MainView.graph, 'viewHistory'),
      viewItem(
        LineIcons.changes,
        'Changes',
        MainView.changes,
        'viewChanges',
        count: changed,
        inWords: changed == 1 ? '1 file changed' : '$changed files changed',
      ),
      // The view on show keeps its place whatever the repository.
      if (isOnGitHub(ref, repo) || view == MainView.github)
        viewItem(
          LineIcons.pullRequests,
          'Pull requests',
          MainView.github,
          'viewPullRequests',
          count: pulls,
          inWords: '$pulls open',
        ),
      (
        icon: LineIcons.stashes,
        label: 'Stashes',
        binding: 'showStashes',
        selected: false,
        count: stashes,
        news: false,
        inWords: '$stashes saved',
        onTap: () => showStashes(ref),
      ),
      (
        icon: LineIcons.branches,
        label: 'Branches',
        binding: 'toggleBranches',
        selected: !settingsOpen && ref.watch(branchDrawerOpenProvider),
        count: 0,
        news: false,
        inWords: '',
        onTap: () => toggleBranchDrawer(ref),
      ),
      activity,
      if (usesLfs(ref, repo) || view == MainView.lfs)
        viewItem(LineIcons.lfs, 'Git LFS', MainView.lfs, 'viewLfs'),
      settings,
    ];
  }

  KeyEventResult _onKey(KeyEvent event, List<_Item> items) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final at = items.indexWhere((item) => _nodes[item.icon]!.hasFocus);
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => at + 1,
      LogicalKeyboardKey.arrowUp => at - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => items.length - 1,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    final next = items[to % items.length];
    // Tab goes out of the rail from here, not to the stop of the last build.
    for (final item in items) {
      _nodes[item.icon]!.skipTraversal = item != next;
    }
    _nodes[next.icon]!.requestFocus();
    return KeyEventResult.handled;
  }

  static const double _gap = 4;

  /// Where each button is: one after the other, the settings at the bottom.
  static Map<Object, Rect> _places(Size size, List<_Item> items) => {
    for (final (i, item) in items.indexed)
      item.icon: Rect.fromLTWH(
        (size.width - _RailButton.side) / 2,
        item.icon == LineIcons.settings
            ? size.height - _RailButton.side
            : i * (_RailButton.side + _gap),
        _RailButton.side,
        _RailButton.side,
      ),
  };

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final items = _items();
    final bindings = ref.watch(
      appSettingsProvider.select((s) => s.keybindings),
    );
    final stop =
        items.where((item) => _nodes[item.icon]!.hasFocus).firstOrNull ??
        items.where((item) => item.selected).firstOrNull ??
        items.first;
    return TapRegion(
      groupId: branchDrawerRegion,
      child: Container(
        width: 52,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: palette.bg2,
          border: Border(right: BorderSide(color: palette.border)),
        ),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) => _onKey(event, items),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: GlidingMarker(
                  selected: items
                      .where((item) => item.selected && !item.isToggle)
                      .firstOrNull
                      ?.icon,
                  places: (size) => _places(size, items),
                  color: palette.bg1,
                  radius: AppRadii.of(context).controlRadius,
                  axis: Axis.vertical,
                ),
              ),
              Column(
                children: [
                  for (final item in items) ...[
                    if (item.icon == LineIcons.settings) const Spacer(),
                    _RailButton(
                      key: ValueKey(item.icon),
                      item: item,
                      tooltip: withShortcut(item.label, bindings[item.binding]),
                      focusNode: _nodes[item.icon]!
                        ..skipTraversal = item != stop,
                    ),
                    if (item.icon != LineIcons.settings)
                      const SizedBox(height: _gap),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailButton extends StatelessWidget {
  const _RailButton({
    required this.item,
    required this.tooltip,
    required this.focusNode,
    super.key,
  });

  static const double side = 40;

  final _Item item;
  final String tooltip;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final count = item.count;
    return Stack(
      children: [
        AppInteractiveSurface(
          onTap: item.onTap,
          selected: item.selected,
          tooltip: tooltip,
          semanticLabel: count == 0 && !item.news
              ? item.label
              : '${item.label}, ${item.inWords}',
          focusNode: focusNode,
          width: side,
          height: side,
          marked: !item.isToggle,
          selectedColor: palette.bg1,
          hoverColor: palette.bg4,
          foregroundColor: item.selected ? palette.accentCurrent : palette.fg2,
          child: (context, visual) =>
              LineIcon(item.icon, size: 19, color: visual.foreground),
        ),
        if (count > 0)
          Positioned(
            top: 3,
            right: 2,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 14),
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  height: 14,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: palette.accentCurrent,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    count > 99 ? '99+' : '$count',
                    // The badge has the size of its corner of the icon.
                    textScaler: TextScaler.noScaling,
                    style: AppTypography.of(context).captionStrong.copyWith(
                      color: palette.onAccentCurrent,
                      fontSize: 10,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ),
          )
        else if (item.news)
          Positioned(
            top: 6,
            right: 6,
            child: IgnorePointer(
              child: SizedBox.square(
                dimension: 8,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.accentCurrent,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
