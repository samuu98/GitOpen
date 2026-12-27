import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/git/published_warning.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/level_stop.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// The commits of the current branch that are not on its remote, the newest
/// first, as far as they are read; the count has them all, and is null when
/// there are more and nobody counted them. The words say why there are none, or
/// what is special about them.
typedef Unpushed = ({
  RepoStatus status,
  List<CommitInfo> commits,
  int? count,
  String? words,
});

final unpushedProvider = FutureProvider.autoDispose
    .family<Unpushed, RepoLocation>((ref, repo) async {
      const read = 30;
      final git = ref.watch(gitReadOperationsProvider);
      final status = await ref.watch(repoStatusProvider(repo).future);
      Unpushed none(String words) =>
          (status: status, commits: const [], count: 0, words: words);
      if (status.headSha == null) return none('This will be the first commit');
      // What no branch of a server has.
      Future<Unpushed> local(List<Branch> remote, String words) async {
        final commits = await git
            .getCommits(
              repo,
              CommitQuery(
                refs: [
                  'HEAD',
                  for (final tip in {for (final b in remote) ?b.tipSha?.value})
                    '^$tip',
                ],
                take: read,
              ),
            )
            .toList();
        return (
          status: status,
          commits: commits,
          count: commits.length < read ? commits.length : null,
          words: words,
        );
      }

      if (status.isDetached) {
        return local(
          await ref.watch(remoteBranchesProvider(repo).future),
          'No branch is checked out: a commit here is on none',
        );
      }
      final hasUpstream = status.upstream != null && !status.isUpstreamGone;
      if (hasUpstream) {
        if (status.ahead == 0) return none('Everything is pushed');
        final commits = await git
            .getCommits(
              repo,
              const CommitQuery(refSpec: '@{upstream}..HEAD', take: read),
            )
            .toList();
        return (
          status: status,
          commits: commits,
          count: status.ahead,
          words: null,
        );
      }
      final remote = await ref.watch(remoteBranchesProvider(repo).future);
      final words = status.isUpstreamGone
          ? 'The upstream of this branch is gone'
          : 'No upstream';
      if (remote.isEmpty) {
        final configured = await ref.read(repoGlanceReaderProvider)
            .hasRemote(repo);
        return local(remote, configured ? words : 'No remote to push to yet');
      }
      final published = await ref.watch(
        publishedOnProvider((repo, status.headSha!)).future,
      );
      if (published != null) {
        return none('$words. This commit is already on $published.');
      }
      final main = remote
          .where((b) => b.name.endsWith('/main') || b.name.endsWith('/master'))
          .firstOrNull;
      final from = main?.tipSha;
      if (from == null) return local(remote, words);
      final commits = await git
          .getCommits(
            repo,
            CommitQuery(refSpec: '${from.value}..HEAD', take: read),
          )
          .toList();
      final count = commits.length < read
          ? commits.length
          : (await git.countDivergence(repo, from, status.headSha!)).right;
      return (status: status, commits: commits, count: count, words: words);
    });

/// What waits under the next commit: the last commits not pushed yet.
class CommitChain extends ConsumerStatefulWidget {
  const CommitChain({required this.repo, required this.level, super.key});
  final RepoLocation repo;

  /// The share of the changed lines taken, from 0 to 1.
  final double level;

  @override
  ConsumerState<CommitChain> createState() => _CommitChainState();
}

class _CommitChainState extends ConsumerState<CommitChain>
    with SingleTickerProviderStateMixin {
  /// Stops on show besides the next commit, and the room one takes.
  static const _stops = 2;
  static const _stopWidth = 125.0;

  /// The newest stop coming in after a commit.
  late final AnimationController _enter;

  @override
  void initState() {
    super.initState();
    _enter = AnimationController(vsync: this, value: 1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_enter.isAnimating && AppMotion.of(context).fast == Duration.zero) {
      _enter.value = 1;
    }
  }

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  void _onChange(AsyncValue<Unpushed>? before, AsyncValue<Unpushed> now) {
    final was = before?.value;
    final first = now.value?.commits.firstOrNull;
    if (was == null || first == null) return;
    // Pushed, reset or switched: only a commit on top of the last one enters.
    final old = was.count;
    if (first.sha == was.status.headSha ||
        first.parentShas.firstOrNull != was.status.headSha ||
        first.sha != now.value!.status.headSha ||
        was.status.currentBranch != now.value!.status.currentBranch ||
        old == null ||
        now.value!.count != old + 1) {
      return;
    }
    final motion = AppMotion.of(context);
    if (motion.rearrange == Duration.zero || _enter.isAnimating) return;
    _enter.value = 0;
    _enter
        .animateTo(1, duration: motion.rearrange, curve: motion.rearrangeCurve)
        .ignore();
  }

  void _open(CommitInfo commit) {
    ref.read(openedCommitProvider(widget.repo.id).notifier).state = commit.sha;
    revealCommit(ref, widget.repo, commit.sha);
  }

  void _add(CommitInfo commit) => unawaited(askToAdd(ref, widget.repo, commit));

  Future<void> _showMenu(CommitInfo commit, Offset at) async {
    final chosen = await AppContextMenu.show<ValueChanged<CommitInfo>>(
      context,
      globalPosition: at,
      entries: [
        additionItem(
          _add,
          whyNot: !ref.read(hasTakenProvider(widget.repo))
              ? nothingTaken
              : ref.read(commitActionProvider).contains(widget.repo.id)
              ? 'a commit is being made'
              : null,
        ),
        AppMenuItem(
          value: _open,
          label: 'Show in History',
          icon: Icons.history,
        ),
      ],
    );
    if (chosen != null && mounted) chosen(commit);
  }

  /// The menu of a commit of the list opens where the list was.
  Offset _under(BuildContext anchor) =>
      (anchor.findRenderObject()! as RenderBox).localToGlobal(Offset.zero);

  /// Lists [commits], for [then] to act on the one chosen.
  Future<void> _showMore(
    BuildContext anchor,
    List<CommitInfo> commits,
    ValueChanged<CommitInfo> then,
  ) async {
    final chosen = await AppContextMenu.showFor<CommitInfo>(
      anchor,
      entries: [
        for (final commit in commits)
          AppMenuItem(
            value: commit,
            label: '${commit.sha.short()}  ${commit.summary}',
          ),
      ],
    );
    if (chosen != null && mounted) then(chosen);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(unpushedProvider(widget.repo), _onChange);
    return LayoutBuilder(
      builder: (context, constraints) => _strip(context, constraints.maxWidth),
    );
  }

  Widget _stop(CommitInfo commit) => ChainStop(
    commit: commit,
    onOpen: () => _open(commit),
    onAdd: () => _add(commit),
    onMenu: (at) => _showMenu(commit, at),
  );

  Widget _strip(BuildContext context, double width) {
    final unpushed = ref.watch(unpushedProvider(widget.repo));
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).body.copyWith(color: palette.fg2);
    final chain = unpushed.value;
    final room = width / MediaQuery.textScalerOf(context).scale(_stopWidth);
    final stops = room < _stops + .5 ? 1 : _stops;
    final shown = chain?.commits.take(stops).toList() ?? const <CommitInfo>[];
    final count = chain?.count;
    final rest = chain?.commits.skip(stops).toList() ?? const <CommitInfo>[];
    final more = count == null ? 'More' : '+${count - shown.length} more';
    final words = unpushed.hasError
        ? 'The commits to push could not be read'
        : chain?.words;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 70),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                LevelStop(level: widget.level),
                for (final (i, commit) in shown.indexed)
                  Flexible(
                    child: i == 0
                        ? FadeTransition(opacity: _enter, child: _stop(commit))
                        : _stop(commit),
                  ),
                if (shown.isEmpty && words != null) ...[
                  const SizedBox(width: 12),
                  Expanded(child: Text(words, style: style)),
                ],
                if (rest.isNotEmpty)
                  Builder(
                    builder: (anchor) => TakenTarget(
                      onDrop: () => unawaited(_showMore(anchor, rest, _add)),
                      builder: (context, {required lit}) =>
                          AppInteractiveSurface(
                            onTap: () {
                              // The button can be gone when one is chosen.
                              final at = _under(anchor);
                              unawaited(
                                _showMore(
                                  anchor,
                                  rest,
                                  (commit) => unawaited(_showMenu(commit, at)),
                                ),
                              );
                            },
                            semanticLabel: '$more commits to push',
                            alignment: null,
                            baseColor: lit ? palette.bgAccent : null,
                            borderColor: lit ? palette.accentCurrent : null,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: (context, visual) => Text(
                              more,
                              style: lit
                                  ? style.copyWith(color: palette.fg0)
                                  : style,
                            ),
                          ),
                    ),
                  ),
              ],
            ),
            if (shown.isNotEmpty && words != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  words,
                  style: AppTypography.of(
                    context,
                  ).meta.copyWith(color: palette.fg2),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Dash extends StatelessWidget {
  const _Dash();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: SizedBox(
      width: 10,
      height: 2,
      child: ColoredBox(color: AppPalette.of(context).fg3),
    ),
  );
}

/// One commit waiting to be pushed. A click opens it in History, and what is
/// taken can be dropped on it.
class ChainStop extends StatelessWidget {
  const ChainStop({
    required this.commit,
    required this.onOpen,
    required this.onAdd,
    required this.onMenu,
    super.key,
  });
  final CommitInfo commit;
  final VoidCallback onOpen;
  final VoidCallback onAdd;
  final Future<void> Function(Offset) onMenu;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final when = relativeTime(commit.committer.when, DateTime.now());
    final summary = commit.summary.isEmpty ? 'No message' : commit.summary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _Dash(),
        Flexible(
          child: TakenTarget(
            onDrop: onAdd,
            builder: (context, {required lit}) => AppInteractiveSurface(
              onTap: onOpen,
              onSecondaryTapDown: (details) => onMenu(details.globalPosition),
              semanticLabel: '$summary, ${commit.sha.short()}, $when',
              tooltip: lit ? null : '$summary\n${commit.sha.short()}, $when',
              alignment: null,
              baseColor: lit ? palette.bgAccent : null,
              borderColor: lit ? palette.accentCurrent : null,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              // What it says while it is lit fits in the same place.
              child: (context, visual) => Stack(
                children: [
                  Visibility.maintain(
                    visible: !lit,
                    child: _words(
                      typography.bodyStrong.copyWith(color: palette.fg0),
                      summary,
                      typography.body.copyWith(color: palette.fg2),
                      commit.sha.short(),
                    ),
                  ),
                  if (lit)
                    Positioned.fill(
                      child: _words(
                        typography.body.copyWith(color: palette.fg0),
                        'Add to',
                        typography.bodyStrong.copyWith(color: palette.fg0),
                        nameOfCommit(commit),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _words(
    TextStyle first,
    String above,
    TextStyle second,
    String below,
  ) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (style, text) in [(first, above), (second, below)])
        Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
    ],
  );
}
