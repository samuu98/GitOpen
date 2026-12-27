import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/code_lines.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/common/selectable_lines.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/github/comment_body.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_mutation.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/github_state.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

Future<bool> confirmRerun(BuildContext context, WorkflowRunInfo run) =>
    ConfirmDialog.show(
      context,
      title: 'Re-run all jobs?',
      body:
          'Every job of the workflow run "${run.name}" on '
          '${run.headBranch} starts again.',
      confirmLabel: 'Re-run all jobs',
    );

/// A workflow run's jobs and steps, with rerun / cancel actions and per-job
/// logs. Auto-refreshes while any job is still running.
class WorkflowRunDetailView extends ConsumerStatefulWidget {
  const WorkflowRunDetailView({
    required this.repo,
    required this.branch,
    required this.slug,
    required this.token,
    required this.run,
    required this.onBack,
    super.key,
  });

  final RepoLocation repo;
  final String? branch;
  final RepoSlug slug;
  final String token;
  final WorkflowRunInfo run;
  final VoidCallback onBack;

  @override
  ConsumerState<WorkflowRunDetailView> createState() =>
      _WorkflowRunDetailViewState();
}

class _WorkflowRunDetailViewState extends ConsumerState<WorkflowRunDetailView> {
  static const _pollInterval = Duration(seconds: 5);
  Timer? _poll;

  ({RepoSlug slug, String token, int runId}) get _key =>
      (slug: widget.slug, token: widget.token, runId: widget.run.id);

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Schedule a single refresh while work is ongoing; cancel once terminal.
  /// One-shot (not periodic) so it never blocks `pumpAndSettle` once done.
  void _schedulePoll({required bool ongoing}) {
    _poll?.cancel();
    if (!ongoing) return;
    _poll = Timer(_pollInterval, () {
      if (mounted) ref.invalidate(githubWorkflowJobsProvider(_key));
    });
  }

  Future<void> _act(
    Future<void> Function() op,
    String successMessage, {
    bool cancel = false,
    bool rerunAll = false,
  }) async {
    if (githubMutationPending(ref, widget.repo, 'run/${widget.run.id}')) return;
    if (rerunAll && (!await confirmRerun(context, widget.run) || !mounted)) {
      return;
    }
    if (cancel) {
      final confirmed = await ConfirmDialog.show(
        context,
        title: 'Cancel workflow run?',
        body: 'The workflow run "${widget.run.name}" will be cancelled.',
        confirmLabel: 'Cancel run',
        dangerous: true,
      );
      if (!confirmed || !mounted) return;
    }
    try {
      await runGitHubMutation<void>(
        ref,
        repo: widget.repo,
        key: 'run/${widget.run.id}',
        slug: widget.slug,
        token: widget.token,
        runId: widget.run.id,
        branch: widget.branch,
        successMessage: successMessage,
        action: op,
      );
    } on Object catch (e) {
      ref.read(actionFeedbackProvider).showActionFailure(errorSentence(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(githubWorkflowJobsProvider(_key));
    final jobs = async.value;
    final ongoing = jobs == null
        ? !widget.run.isCompleted
        : jobs.any((j) => !j.isCompleted);
    _schedulePoll(ongoing: ongoing);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context),
        Expanded(
          child: SkeletonHandoff(
            skeleton: const SkeletonList(),
            child: async.when(
              skipLoadingOnReload: true,
              loading: () => null,
              error: (e, _) => GitHubApiErrorView(
                repo: widget.repo,
                error: e,
                onRetry: () => ref.invalidate(githubWorkflowJobsProvider(_key)),
              ),
              data: (jobs) => jobs.isEmpty
                  ? const AppEmptyState(
                      icon: Icons.play_circle_outline,
                      title: 'No jobs in this run',
                    )
                  : ListView(
                      children: [
                        for (final job in jobs)
                          _JobSection(
                            slug: widget.slug,
                            token: widget.token,
                            job: job,
                          ),
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context) {
    final palette = AppPalette.of(context);
    final run = widget.run;
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final failed = run.conclusion == 'failure';
    final pending = githubMutationPending(ref, widget.repo, 'run/${run.id}');
    return Container(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: spacing.xs,
        vertical: spacing.sm,
      ),
      child: Row(
        children: [
          AppIconButton(
            icon: Icons.arrow_back,
            tooltip: 'Back to runs',
            onPressed: widget.onBack,
          ),
          SizedBox(width: spacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  run.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: typography.title.copyWith(color: palette.fg0),
                ),
                SizedBox(height: spacing.xxs),
                Wrap(
                  spacing: spacing.md,
                  runSpacing: spacing.xxs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    GitHubStateLabel(
                      workflowState(run.status, run.conclusion, palette),
                    ),
                    Text(
                      run.headBranch,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                    if (run.duration case final duration?)
                      Text(
                        runDuration(duration),
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(width: spacing.sm),
          if (pending) ...[
            const PendingMark(),
            SizedBox(width: spacing.sm),
          ],
          if (!run.isCompleted)
            AppIconButton(
              icon: Icons.cancel_outlined,
              tooltip: 'Cancel run',
              onPressed: pending
                  ? null
                  : () => _act(
                      () => ref
                          .read(gitHubApiProvider)
                          .cancelWorkflowRun(
                            widget.slug,
                            run.id,
                            token: widget.token,
                          ),
                      'Workflow run cancelled.',
                      cancel: true,
                    ),
            ),
          if (failed)
            AppButton.secondary(
              compact: true,
              label: 'Re-run failed',
              tooltip: 'Re-run failed jobs',
              onPressed: pending
                  ? null
                  : () => _act(
                      () => ref
                          .read(gitHubApiProvider)
                          .rerunFailedJobs(
                            widget.slug,
                            run.id,
                            token: widget.token,
                          ),
                      'Failed jobs started again.',
                    ),
            ),
          SizedBox(width: spacing.xs),
          AppButton.secondary(
            compact: true,
            label: 'Re-run all',
            tooltip: 'Re-run all jobs',
            onPressed: pending
                ? null
                : () => _act(
                    () => ref
                        .read(gitHubApiProvider)
                        .rerunWorkflowRun(
                          widget.slug,
                          run.id,
                          token: widget.token,
                        ),
                    'Workflow run started again.',
                    rerunAll: true,
                  ),
          ),
          AppIconButton(
            icon: Icons.open_in_new,
            tooltip: 'Open on GitHub',
            onPressed: () => unawaited(openOnTheWeb(Uri.parse(run.htmlUrl))),
          ),
        ],
      ),
    );
  }
}

class _JobSection extends StatelessWidget {
  const _JobSection({
    required this.slug,
    required this.token,
    required this.job,
  });

  final RepoSlug slug;
  final String token;
  final WorkflowJob job;

  static const double _readable = 760;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final duration = job.duration;
    return HairlineRow(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          spacing.md,
          spacing.sm,
          spacing.sm,
          spacing.sm,
        ),
        child: Align(
          alignment: Alignment.topLeft,
          heightFactor: 1,
          child: ConstrainedBox(
            // How a step went stays near its name in a wide window.
            constraints: const BoxConstraints(maxWidth: _readable),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        job.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: typography.bodyStrong.copyWith(
                          color: palette.fg0,
                        ),
                      ),
                    ),
                    SizedBox(width: spacing.sm),
                    GitHubStateLabel(
                      workflowState(job.status, job.conclusion, palette),
                    ),
                    if (duration != null) ...[
                      SizedBox(width: spacing.sm),
                      Text(
                        runDuration(duration),
                        style: typography.meta.copyWith(color: palette.fg2),
                      ),
                    ],
                    SizedBox(width: spacing.xs),
                    AppIconButton(
                      icon: Icons.article_outlined,
                      tooltip: 'View job log',
                      onPressed: () => WorkflowLogDialog.show(
                        context,
                        slug: slug,
                        token: token,
                        jobId: job.id,
                        jobName: job.name,
                      ),
                    ),
                  ],
                ),
                for (final step in job.steps) _StepRow(step: step),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step});

  final WorkflowStep step;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(top: spacing.xxs, right: spacing.xs),
      child: Row(
        children: [
          Flexible(
            child: Text(
              step.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg2),
            ),
          ),
          SizedBox(width: spacing.sm),
          GitHubStateLabel(
            workflowState(step.status, step.conclusion, palette),
          ),
        ],
      ),
    );
  }
}

/// Modal showing a single job's full log text, fetched on open.
class WorkflowLogDialog extends ConsumerStatefulWidget {
  const WorkflowLogDialog({
    required this.slug,
    required this.token,
    required this.jobId,
    required this.jobName,
    super.key,
  });

  final RepoSlug slug;
  final String token;
  final int jobId;
  final String jobName;

  static Future<void> show(
    BuildContext context, {
    required RepoSlug slug,
    required String token,
    required int jobId,
    required String jobName,
  }) => showDialog<void>(
    context: context,
    builder: (_) => WorkflowLogDialog(
      slug: slug,
      token: token,
      jobId: jobId,
      jobName: jobName,
    ),
  );

  @override
  ConsumerState<WorkflowLogDialog> createState() => _WorkflowLogDialogState();
}

class _WorkflowLogDialogState extends ConsumerState<WorkflowLogDialog> {
  static const double _width = 760;
  static const double _height = 520;

  final _closed = Completer<void>();
  late Future<String> _log = _load();

  Future<String> _load() => ref
      .read(gitHubApiProvider)
      .jobLogs(
        widget.slug,
        widget.jobId,
        token: widget.token,
        cancelled: _closed.future,
      );

  @override
  void dispose() {
    _closed.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Dialog(
      backgroundColor: palette.bg2,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadii.of(context).dialogRadius,
        side: BorderSide(color: palette.border),
      ),
      child: SizedBox(
        width: _width,
        height: _height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                spacing.lg,
                spacing.md,
                spacing.sm,
                spacing.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Log — ${widget.jobName}',
                      overflow: TextOverflow.ellipsis,
                      style: typography.bodyStrong.copyWith(color: palette.fg0),
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.close,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: FutureBuilder<String>(
                future: _log,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const SkeletonHandoff(
                      skeleton: SkeletonList(),
                      child: null,
                    );
                  }
                  if (snapshot.hasError) {
                    return AppErrorState(
                      message: 'Could not load the log',
                      detail: '${snapshot.error}',
                      onRetry: () => setState(() => _log = _load()),
                    );
                  }
                  final text = snapshot.data ?? '';
                  return _LogLines(text);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogLines extends StatefulWidget {
  const _LogLines(this.raw);

  final String raw;

  @override
  State<_LogLines> createState() => _LogLinesState();
}

class _LogLinesState extends State<_LogLines> {
  static final _prefix = RegExp(
    r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z\s?',
  );
  static final _codes = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');
  static final _mark = RegExp(r'^##\[(\w+)\]');
  final _lines = <String>[];
  final _errors = <int>[];
  final _matches = <int>[];
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _focus = FocusNode();
  int _error = 0;
  int _match = 0;
  int _cells = 0;
  double _height = 0;

  @override
  void initState() {
    super.initState();
    for (final raw in LineSplitter.split(widget.raw)) {
      var line = raw.replaceFirst(_prefix, '').replaceAll(_codes, '');
      if (line.startsWith('##[endgroup]')) continue;
      if (_mark.firstMatch(line) case final mark?) {
        line = line.substring(mark.end);
        if (mark[1] == 'error') {
          _errors.add(_lines.length);
          line = line.trimLeft();
          if (line.isEmpty) line = 'Error';
        }
      }
      _lines.add(line);
      _cells = math.max(_cells, line.length);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _isError(int line) {
    final i = lowerBound(_errors, line);
    return i < _errors.length && _errors[i] == line;
  }

  void _goTo(int line) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final offset = line == _lines.length
        ? position.maxScrollExtent
        : line * _height - position.viewportDimension / 3;
    position.jumpTo(offset.clamp(0, position.maxScrollExtent).toDouble());
  }

  void _find(String value) {
    final query = value.toLowerCase();
    _matches.clear();
    if (query.isNotEmpty) {
      for (var i = 0; i < _lines.length; i++) {
        if (_lines[i].toLowerCase().contains(query)) _matches.add(i);
      }
    }
    setState(() => _match = 0);
    if (_matches.isNotEmpty) _goTo(_matches.first);
  }

  void _step(int by, {required bool errors}) {
    final lines = errors ? _errors : _matches;
    if (lines.isEmpty) return;
    final i = ((errors ? _error : _match) + by) % lines.length;
    setState(() {
      if (errors) {
        _error = i;
      } else {
        _match = i;
      }
    });
    _goTo(lines[i]);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final metrics = CodeMetrics.of(context);
    if (_height != metrics.rowHeight) {
      final top = _scroll.hasClients ? _scroll.offset / _height : null;
      _height = metrics.rowHeight;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        if (top == null) {
          _goTo(_errors.firstOrNull ?? _lines.length);
        } else {
          _scroll.jumpTo(
            math.min(top * _height, _scroll.position.maxScrollExtent),
          );
        }
      });
    }
    if (_lines.isEmpty) {
      return Center(child: Text('(empty log)', style: metrics.style));
    }
    final meta = AppTypography.of(context).meta.copyWith(color: palette.fg2);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          _focus.requestFocus();
          _search.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _search.text.length,
          );
        },
      },
      child: Focus(
        autofocus: true,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.all(spacing.sm),
              child: Row(
                children: [
                  Expanded(
                    child: SearchBox(
                      controller: _search,
                      focusNode: _focus,
                      hint: 'Find in log (Ctrl+F)',
                      onChanged: _find,
                      onSubmitted: () => _step(1, errors: false),
                    ),
                  ),
                  for (final errors in [false, true])
                    if (errors
                        ? _errors.isNotEmpty
                        : _search.text.isNotEmpty) ...[
                      SizedBox(width: spacing.xs),
                      Text(
                        errors
                            ? 'Error ${_error + 1}/${_errors.length}'
                            : _matches.isEmpty
                            ? 'No matches'
                            : '${_match + 1}/${_matches.length}',
                        style: errors
                            ? meta.copyWith(color: palette.accentErr)
                            : meta,
                      ),
                      if ((errors ? _errors : _matches).length > 1)
                        for (final by in [-1, 1])
                          AppIconButton(
                            icon: by < 0
                                ? Icons.keyboard_arrow_up
                                : Icons.keyboard_arrow_down,
                            tooltip:
                                '${by < 0 ? 'Previous' : 'Next'} '
                                '${errors ? 'error' : 'match'}',
                            onPressed: () => _step(by, errors: errors),
                          ),
                    ],
                  SizedBox(width: spacing.sm),
                  AppButton.secondary(
                    compact: true,
                    label: 'Copy all',
                    icon: Icons.copy,
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: widget.raw)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SelectableLines(
                lines: _lines,
                child: CodeScroll(
                  vertical: _scroll,
                  width: metrics.widthOf(_cells),
                  slivers: [
                    SliverFixedExtentList.builder(
                      itemExtent: _height,
                      itemCount: _lines.length,
                      itemBuilder: (context, i) {
                        final error = _isError(i);
                        final found =
                            _matches.isNotEmpty && _matches[_match] == i;
                        final current =
                            _errors.length > 1 && _errors[_error] == i;
                        return ColoredBox(
                          color: found || current ? palette.bg3 : palette.bg2,
                          child: Padding(
                            padding: EdgeInsets.only(left: spacing.md),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: SelectableLine(
                                index: i,
                                child: Text(
                                  _lines[i],
                                  softWrap: false,
                                  strutStyle: metrics.strut,
                                  style: metrics.style.copyWith(
                                    color: error
                                        ? palette.accentErr
                                        : found
                                        ? palette.accentCurrent
                                        : palette.fg0,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
