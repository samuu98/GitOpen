import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/file_summary.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_frame.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/conflicts/conflict_saving.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/conflict_words.dart';
import 'package:gitopen/ui/conflicts/text_conflict_view.dart';
import 'package:gitopen/ui/conflicts/whole_file_view.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Resolves one file in conflict: its conflicts one after the other when it
/// holds the text of both sides, or else the file as a whole.
///
/// Going on from the last conflict writes the file, as long as nothing else
/// changed it, and stages it, so that git takes it as resolved: then
/// [onResolved] is called. What is not saved is kept in
/// [conflictDraftsProvider], and is still there when the view comes back.
class ConflictFileView extends ConsumerStatefulWidget {
  const ConflictFileView({
    required this.repo,
    required this.entry,
    required this.ours,
    required this.theirs,
    required this.onResolved,
    required this.onOpenExternal,
    super.key,
    this.stopped,
    this.stop,
    this.files = const [],
    this.onFile,
    this.onStep,
  });

  final RepoLocation repo;
  final WorkingFileEntry entry;
  final SideLook ours;
  final SideLook theirs;

  /// The operation in progress, if any, and what tells this stop of it from
  /// another one on the same file.
  final StoppedOperation? stopped;
  final Object? stop;

  /// Every file in conflict, this one too.
  final List<String> files;
  final ValueChanged<String>? onFile;

  /// Called after the file is resolved. It has to work without this view: the
  /// refresh can take it away first.
  final Future<void> Function() onResolved;
  final VoidCallback onOpenExternal;

  /// Skips the commit, commits it empty, or aborts.
  final Future<void> Function(OperationStep step)? onStep;

  @override
  ConsumerState<ConflictFileView> createState() => _ConflictFileViewState();
}

class _ConflictFileViewState extends ConsumerState<ConflictFileView> {
  /// Below this the parts are one under the other, and scroll together.
  static const _leastWidth = 560.0;
  static const _leastHeight = 420.0;

  late final AppLifecycleListener _lifecycle;
  ConflictDraft? _draft;
  bool _loaded = false;
  bool _busy = false;

  /// Why the text cannot be edited here.
  String? _refusal;
  String? _error;

  /// What is on disk now, null in it for no file, when it is not what [_draft]
  /// was read from and there is typed text to lose.
  ({Uint8List? bytes})? _onDisk;

  RepoLocation get _repo => widget.repo;
  String get _path => widget.entry.path;
  UnmergedKind get _kind => widget.entry.unmerged ?? UnmergedKind.bothModified;
  ConflictDrafts get _drafts => ref.read(conflictDraftsProvider);
  WholeFileChoice? get _choice => _drafts.choiceOf(_repo, _path, widget.stop);
  int get _filesLeft => widget.files.isEmpty ? 0 : widget.files.length - 1;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _read);
    unawaited(_read());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// Reads the file, and shows it again when it is not what is on screen. The
  /// choices on conflicts that did not change stay; typed text stays until the
  /// user says which of the two to go on with.
  Future<void> _read() async {
    if (widget.entry.isSubmodule) {
      setState(() => _loaded = true);
      return;
    }
    final git = ref.read(gitReadOperationsProvider);
    ConflictDraft? now() => _draft ?? _drafts.of(_repo, _path, widget.stop);
    if (now() == null) {
      await _drafts.restore(_repo, _path, widget.stop);
      if (!mounted) return;
    }
    final Uint8List? bytes;
    final int markerSize;
    try {
      bytes = await git.readWorkingFile(_repo, _path);
      markerSize = await git.conflictMarkerSize(_repo, _path);
    } on GitReadException catch (error) {
      if (!mounted) return;
      setState(() {
        final message = 'Could not read file: ${error.message}';
        _loaded ? _error = message : _refusal = message;
        _draft ??= now();
        _loaded = true;
      });
      return;
    }
    if (!mounted || _busy) return;
    final before = now();
    const same = ListEquality<int>();
    if (before != null && same.equals(bytes, before.bytes)) {
      before.markChangedOnDisk(changed: false);
      setState(() {
        _draft = before;
        _onDisk = null;
        _refusal = null;
        _loaded = true;
      });
      return;
    }
    if (before != null && before.hasTyped) {
      before.markChangedOnDisk(changed: true);
      setState(() {
        _draft = before;
        _onDisk = (bytes: bytes);
        _loaded = true;
      });
      return;
    }
    _use(bytes, markerSize, before);
  }

  /// Goes on with [bytes], and with the choices of [before] that still fit.
  void _use(Uint8List? bytes, int markerSize, ConflictDraft? before) {
    ConflictDraft? draft;
    String? refusal;
    if (bytes != null) {
      try {
        draft = ConflictDraft(
          bytes: bytes,
          text: ConflictText.decode(bytes),
          markerSize: markerSize,
          stop: widget.stop,
        );
      } on FormatException catch (error) {
        refusal = error.message;
      }
    }
    if (draft != null && draft.conflicts.isEmpty) draft = null;
    if (before != null && draft != null) {
      draft
        ..choices = carryChoices(
          before.segments,
          before.choices,
          draft.segments,
        )
        ..current = before.current.clamp(0, draft.conflicts.length - 1);
    }
    draft == null
        ? _drafts.forget(_repo, _path)
        : _drafts.keep(_repo, _path, draft);
    setState(() {
      _error = before == null
          ? null
          : 'File changed on disk. It was read again: check your choices.';
      _draft = draft;
      _onDisk = null;
      _refusal = refusal;
      _loaded = true;
    });
  }

  /// Runs [action] once at a time, and says why it did not get to its end.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (!mounted) rethrow;
      _error = 'Could not finish: ${errorSentence(error)}';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save(ConflictDraft draft) async {
    final drafts = _drafts;
    final onResolved = widget.onResolved;
    final (:end, :error) = await saveConflict(ref, _repo, _path, draft);
    if (end == SaveEnd.resolved || end == SaveEnd.nested) {
      drafts.forget(_repo, _path);
    }
    if (end == SaveEnd.resolved) return onResolved();
    if (!mounted) return;
    if (end == SaveEnd.failed) return setState(() => _error = error);
    if (end == SaveEnd.nested) _draft = null;
    _busy = false;
    await _read();
  }

  Future<void> _resolveWhole(WholeFileChoice choice) async {
    final drafts = _drafts;
    final onResolved = widget.onResolved;
    if (await resolveWholeFile(
      context,
      ref,
      _repo,
      widget.entry,
      choice,
      sides: (ours: widget.ours.side, theirs: widget.theirs.side),
      op: widget.stopped?.op,
    )) {
      drafts.forget(_repo, _path);
      await onResolved();
    }
  }

  Future<void> _toggle(Choice side) async {
    final draft = _draft!;
    final segment = draft.conflicts[draft.current];
    if (draft.isTyped(segment) &&
        draft.block(segment).lines.isNotEmpty &&
        !await ask(context, typedQuestion)) {
      return;
    }
    if (mounted) setState(() => draft.toggle(segment, side));
  }

  void _choose(WholeFileChoice choice) => setState(
    () => _drafts.choose(
      _repo,
      _path,
      widget.stop,
      _choice == choice ? null : choice,
    ),
  );

  void _keep(Choice side) => _draft == null
      ? _choose(
          side == Choice.ours ? WholeFileChoice.ours : WholeFileChoice.theirs,
        )
      : unawaited(_toggle(side));

  void _show(int conflict) => setState(() => _draft!.current = conflict);

  VoidCallback? _step(int by) {
    final draft = _draft;
    if (draft == null || draft.conflicts.length < 2) return null;
    final count = draft.conflicts.length;
    return () => _show((draft.current + by + count) % count);
  }

  /// The next conflict that is not solved here, or the next file.
  VoidCallback? get _skip {
    if (_draft?.nextUnsolved case final next?) return () => _show(next);
    final files = widget.files;
    final onFile = widget.onFile;
    if (files.length < 2 || onFile == null) return null;
    return () => onFile(files[(files.indexOf(_path) + 1) % files.length]);
  }

  /// Goes on from what is on screen, once it is solved.
  VoidCallback? get _go {
    if (_busy || !_loaded || _onDisk != null) return null;
    if (_draft case final draft?) {
      if (!draft.isSolved(draft.conflicts[draft.current])) return null;
      if (draft.nextUnsolved case final next?) return () => _show(next);
      return () => _run(() => _save(draft));
    }
    final choice = _choice;
    return choice == null ? null : () => _run(() => _resolveWhole(choice));
  }

  /// What can be done with the file as a whole while its text is on screen,
  /// and the way out to another program.
  List<(String, VoidCallback?)> get _menu {
    (String, VoidCallback?) whole(String label, WholeFileChoice choice) =>
        (label, _busy ? null : () => _run(() => _resolveWhole(choice)));
    String name(SideLook look) => shortSideName(look.side.phrase);
    return [
      if (_draft != null)
        if (_kind.hasBothSides) ...[
          whole('Take all of ${name(widget.ours)}', WholeFileChoice.ours),
          whole('Take all of ${name(widget.theirs)}', WholeFileChoice.theirs),
          whole('Mark resolved as it is on disk', WholeFileChoice.disk),
        ] else ...[
          whole(
            'Keep the file as it is on disk',
            _kind == UnmergedKind.bothDeleted
                ? WholeFileChoice.disk
                : sideHasFile(_kind, ours: true)
                ? WholeFileChoice.ours
                : WholeFileChoice.theirs,
          ),
          whole(
            'Delete the file',
            sideHasFile(_kind, ours: true)
                ? WholeFileChoice.theirs
                : WholeFileChoice.ours,
          ),
        ],
      ('Open external editor', widget.onOpenExternal),
    ];
  }

  String get _position {
    // The list holds only the files that are left.
    final left = math.max(1, widget.files.length);
    final at = math.max(0, widget.files.indexOf(_path)) + 1;
    final file = switch (widget.stopped) {
      StoppedOperation(:final resolved) =>
        'File ${resolved.length + at} of ${resolved.length + left}',
      // Git does not say how many files a stash had in conflict.
      null => left == 1 ? 'Last file' : '$left files left',
    };
    return switch (_draft) {
      null => file,
      final draft =>
        '$file, conflict ${draft.current + 1} of ${draft.conflicts.length}',
    };
  }

  String? get _explanation {
    final sides = (ours: widget.ours.side, theirs: widget.theirs.side);
    if (_draft case final draft?) {
      final segment = draft.conflicts[draft.current];
      final endings = lineEndingChange(
        draft.sideOf(segment, Choice.ours).block.lines,
        draft.sideOf(segment, Choice.theirs).block.lines,
      );
      if (_kind == UnmergedKind.bothModified) return endings;
      return [explainConflict(widget.entry, sides), ?endings].join(' ');
    }
    final ours = SideContent.of(widget.entry, ours: true);
    final isText = ours == SideContent.file || ours == SideContent.executable;
    const solved =
        'No conflict markers were found in this file: it may be resolved '
        'already.';
    return [
      explainConflict(widget.entry, sides),
      if (_refusal case final refusal?)
        refusal
      else if (_kind.hasBothSides &&
          isText &&
          ours == SideContent.of(widget.entry, ours: false))
        solved,
    ].join(' ');
  }

  String get _goLabel {
    if (_draft?.nextUnsolved != null || _filesLeft > 0) return 'Next conflict';
    return widget.stopped == null ? 'Finish' : 'Continue';
  }

  /// What going on does, when that is more than showing what is next.
  String? get _goLine => switch (widget.stopped) {
    StoppedOperation(op: InProgressOp.merge) when _goLabel != 'Continue' =>
      'Both branches stay as they are until the merge is finished',
    final stopped? when _goLabel == 'Continue' => stepLine(
      stopped,
      OperationStep.resume,
    ),
    _ => null,
  };

  Future<void> _runStep(OperationStep step) =>
      _run(() async => widget.onStep?.call(step));

  Widget _body({required double height, required bool stacked}) {
    if (!_loaded) {
      return const SizedBox(
        height: _leastHeight / 2,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final draft = _draft;
    if (draft == null) {
      final view = WholeFileView(
        repo: _repo,
        entry: widget.entry,
        ours: widget.ours,
        theirs: widget.theirs,
        choice: _choice,
        onChoose: _busy ? null : _choose,
        stacked: stacked,
        height: height,
      );
      return stacked ? view : SingleChildScrollView(child: view);
    }
    return TextConflictView(
      draft: draft,
      ours: widget.ours,
      theirs: widget.theirs,
      height: height,
      stacked: stacked,
      onToggle: _busy ? null : _toggle,
      onNeither: _busy
          ? null
          : () => setState(
              () => draft.keepNeither(draft.conflicts[draft.current]),
            ),
      onEdited: () => setState(() {}),
      onLongLine: () => setState(
        () => _error =
            'This line is too long to be edited here. Open the file in the '
            'external editor.',
      ),
    );
  }

  List<Widget> _notices() => [
    if (_onDisk case (:final bytes))
      ConflictNotice(
        text:
            'The file ${bytes == null ? 'was deleted' : 'changed'} on disk '
            'after you wrote here. Which one do you want to go on with?',
        actions: [
          (
            'Use the file on disk',
            () => _use(bytes, _draft!.markerSize, _draft),
          ),
          (
            'Keep what I wrote',
            () => setState(() {
              // The user saw it: it may be written over.
              _draft!
                ..bytes = bytes
                ..markChangedOnDisk(changed: false);
              _onDisk = null;
            }),
          ),
        ],
      ),
    if (_error case final error?) ConflictNotice(text: error),
  ];

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final onStep = _busy || widget.onStep == null ? null : _runStep;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.digit1, alt: true): () =>
            _busy ? null : _keep(Choice.ours),
        const SingleActivator(LogicalKeyboardKey.digit2, alt: true): () =>
            _busy ? null : _keep(Choice.theirs),
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
            _go?.call(),
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () =>
            _step(-1)?.call(),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
            _step(1)?.call(),
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: ColoredBox(
          color: AppPalette.of(context).bg1,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  constraints.maxWidth < _leastWidth * scale ||
                  constraints.maxHeight < _leastHeight * scale;
              final body = _body(
                height: constraints.maxHeight,
                stacked: stacked,
              );
              final parts = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: spacing.md,
                children: [
                  ConflictHeader(
                    path: _path,
                    position: _loaded ? _position : '',
                    files: widget.files,
                    onFile: _busy ? null : widget.onFile,
                    explanation: _loaded ? _explanation : null,
                    stopped: widget.stopped,
                    menu: _menu,
                    onPrevious: _step(-1),
                    onNext: _step(1),
                    onSkip: _busy ? null : _skip,
                    onAbort: onStep == null
                        ? null
                        : () => onStep(OperationStep.abort),
                    stacked: stacked,
                  ),
                  ..._notices(),
                  if (stacked) body else Flexible(child: body),
                  ConflictFooter(
                    stacked: stacked,
                    label: _goLabel,
                    line: _goLine,
                    safety: switch (widget.stopped) {
                      final stopped? => safetyLine(
                        ref.watch(waitingPointProvider(widget.repo)).value,
                        stopped,
                      ),
                      null => null,
                    },
                    onGo: _go,
                    stopped: widget.stopped,
                    onStep: onStep,
                  ),
                ],
              );
              final padding = EdgeInsets.symmetric(
                horizontal: stacked ? spacing.md : spacing.xl,
                vertical: spacing.md,
              );
              return stacked
                  ? SingleChildScrollView(padding: padding, child: parts)
                  : Padding(padding: padding, child: parts);
            },
          ),
        ),
      ),
    );
  }
}
