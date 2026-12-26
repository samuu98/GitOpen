import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/lost_work.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/undo_actions.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

/// The work of [repo] that nothing reaches any more, newest first, each with
/// the way to have it back next to what is there now.
class RecoverView extends ConsumerStatefulWidget {
  const RecoverView({required this.repo, super.key});
  final RepoLocation repo;

  @override
  ConsumerState<RecoverView> createState() => _RecoverViewState();
}

class _RecoverViewState extends ConsumerState<RecoverView> {
  StreamSubscription<LostWorkFound>? _search;
  List<LostWork>? _work;
  bool _searching = true;
  bool _stopped = false;
  Object? _error;
  final Set<Object> _expanded = {};

  static Object _idOf(LostWork work) => work.point ?? work.sha!;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    unawaited(_search?.cancel());
    super.dispose();
  }

  void _start() {
    unawaited(_search?.cancel());
    _searching = true;
    _stopped = false;
    _error = null;
    _search = ref
        .read(lostWorkOperationsProvider)
        .find(widget.repo)
        .listen(
          (found) => setState(() {
            _work = found.work;
            _searching = found.searching;
          }),
          onError: (Object error) => setState(() {
            _error = error;
            _searching = false;
          }),
          onDone: () => setState(() => _searching = false),
        );
  }

  void _stop() {
    unawaited(_search?.cancel());
    setState(() {
      _searching = false;
      _stopped = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    // An action can lose work, or bring it back.
    ref.listen(
      operationsProvider.select(
        (ops) => ops
            .where(
              (op) =>
                  op.repo?.id == widget.repo.id &&
                  op.kind != OpKind.fetch &&
                  op.finishedAt != null,
            )
            .firstOrNull
            ?.id,
      ),
      (_, _) => setState(_start),
    );
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: spacing.panel,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recover lost work',
                      style: typography.title.copyWith(color: palette.fg0),
                    ),
                    SizedBox(height: spacing.xxs),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _searching
                            ? 'Looking for dropped stashes and other commits…'
                            : _stopped
                            ? 'The search was stopped, so some may be missing.'
                            : 'What no branch, tag or stash leads to any more. '
                                  'Bringing it back never moves what is there.',
                        style: typography.caption.copyWith(color: palette.fg2),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: spacing.md),
              if (_searching)
                AppButton.secondary(label: 'Stop', onPressed: _stop)
              else
                AppButton.secondary(
                  label: 'Search again',
                  onPressed: () => setState(_start),
                ),
            ],
          ),
        ),
        Divider(height: 1, color: palette.border),
        Expanded(child: _buildList()),
      ],
    );
  }

  Widget _buildList() {
    final work = _work;
    if (_error case final error?) {
      return AppErrorState(
        message: 'Could not look for lost work',
        detail: '$error',
        onRetry: () => setState(_start),
      );
    }
    if (work == null || (work.isEmpty && _searching)) {
      return _searching
          ? const AppLoadingState.list()
          : const SizedBox.shrink();
    }
    if (work.isEmpty) {
      return const AppEmptyState(
        icon: Icons.settings_backup_restore,
        title: 'Nothing is lost',
        message:
            'Deleted branches, dropped stashes and commits a reset left behind '
            'are listed here.',
      );
    }
    return ListView.separated(
      itemCount: work.length,
      separatorBuilder: (context, _) =>
          Divider(height: 1, color: AppPalette.of(context).border),
      itemBuilder: (_, i) {
        final id = _idOf(work[i]);
        return _LostRow(
          key: ValueKey(id),
          repo: widget.repo,
          work: work[i],
          expanded: _expanded.contains(id),
          onToggle: () => setState(() {
            if (!_expanded.remove(id)) _expanded.add(id);
          }),
        );
      },
    );
  }
}

class _LostRow extends ConsumerWidget {
  const _LostRow({
    required this.repo,
    required this.work,
    required this.expanded,
    required this.onToggle,
    super.key,
  });
  final RepoLocation repo;
  final LostWork work;
  final bool expanded;
  final VoidCallback onToggle;

  static final _date = DateFormat('yyyy-MM-dd HH:mm');
  static const _shownFiles = 200;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final caption = typography.caption.copyWith(color: palette.fg2);
    final busy = ref.watch(busyProvider.select((busy) => busy.isBusy));
    final files = work.files;
    final (icon, kind) = switch (work.kind) {
      LostKind.branch => (Icons.alt_route, 'Branch'),
      LostKind.stash => (Icons.inventory_2_outlined, 'Stash'),
      LostKind.commit => (Icons.commit, 'Commit'),
      LostKind.files => (Icons.insert_drive_file_outlined, 'Files'),
    };
    final subject = work.message.split('\n').first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onToggle,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: spacing.md,
              vertical: spacing.sm,
            ),
            child: Row(
              children: [
                Icon(icon, size: 16, color: palette.fg2, semanticLabel: kind),
                SizedBox(width: spacing.md),
                Expanded(
                  child: Semantics(
                    expanded: expanded,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          work.title,
                          maxLines: expanded ? null : 1,
                          overflow: expanded ? null : TextOverflow.ellipsis,
                          style: typography.bodyStrong.copyWith(
                            color: palette.fg0,
                          ),
                        ),
                        SizedBox(height: spacing.xxs),
                        Text(
                          [
                            work.reason,
                            _date.format(work.lostAt.toLocal()),
                            if (work.author.isNotEmpty) work.author,
                            if (work.commits > 1) '${work.commits} commits',
                          ].join('  ·  '),
                          style: caption,
                        ),
                        if (!expanded &&
                            work.kind == LostKind.branch &&
                            subject.isNotEmpty)
                          Text(
                            subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: caption,
                          ),
                        if (!expanded && files != null && files.isNotEmpty)
                          Text(
                            [
                              ...files.take(3),
                              if (files.length > 3)
                                'and ${files.length - 3} more',
                            ].join(', '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: caption,
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(width: spacing.md),
                AppButton.secondary(
                  label: work.sha == null
                      ? 'Copy to a new folder…'
                      : 'Bring it back here',
                  compact: true,
                  onPressed: busy ? null : () => _bringBack(ref),
                ),
                SizedBox(width: spacing.xs),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 14,
                  color: palette.fg2,
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          Padding(
            padding: EdgeInsets.fromLTRB(
              spacing.md * 2 + 16,
              0,
              spacing.md,
              spacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (work.sha case final sha?) ...[
                  SelectableText(
                    sha.value,
                    style: typography.monoSmall.copyWith(color: palette.fg2),
                  ),
                  SizedBox(height: spacing.sm),
                  SelectableText(
                    work.message.isEmpty ? 'No message' : work.message,
                    style: typography.body.copyWith(color: palette.fg0),
                  ),
                  SizedBox(height: spacing.sm),
                ],
                Text(
                  switch (files?.length) {
                    null => 'Its files are not read yet.',
                    0 => 'It changes no file.',
                    1 => '1 file',
                    final count => '$count files',
                  },
                  style: caption,
                ),
                for (final path in (files ?? const <String>[]).take(
                  _shownFiles,
                ))
                  Text(
                    path,
                    style: typography.monoSmall.copyWith(color: palette.fg0),
                  ),
                if ((files?.length ?? 0) > _shownFiles)
                  Text(
                    'and ${files!.length - _shownFiles} more',
                    style: caption,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  void _bringBack(WidgetRef ref) => unawaited(
    work.sha == null
        ? ref.read(undoActionsProvider).recover(repo, work.point!)
        : ref.read(gitActionsControllerProvider).bringBack(repo, work),
  );
}
