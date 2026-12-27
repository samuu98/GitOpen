import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/common/measured_height.dart';
import 'package:gitopen/ui/git/published_warning.dart';
import 'package:gitopen/ui/git/undo_actions.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/commit_options.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/taken_lines.dart';

/// The first line of the message of the last commit.
final headSubjectProvider = FutureProvider.autoDispose
    .family<String?, RepoLocation>((ref, repo) async {
      final head = (await ref.watch(repoStatusProvider(repo).future)).headSha;
      if (head == null) return null;
      final message = await ref
          .watch(gitReadOperationsProvider)
          .getCommitFullMessage(repo, head);
      return message?.trim().split('\n').first;
    });

/// What a commit would say wrong because only one side of a replaced line is
/// taken, or null.
String? halvesTaken(List<SheetFile> files, StagingState staging) {
  var both = 0;
  var none = 0;
  for (final file in files) {
    if (!file.byLine || staging.takes(file) != null) continue;
    for (final block in file.blocks) {
      for (final (:removed, :added) in block.replaced) {
        final takesOld = staging.isTaken(file, removed);
        if (takesOld == staging.isTaken(file, added)) continue;
        takesOld ? none++ : both++;
      }
    }
  }
  String times(int count) => count == 1 ? '' : ' ($count lines)';
  return switch ((both, none)) {
    (0, 0) => null,
    (_, 0) => 'Takes the new line and keeps the old one too${times(both)}',
    (0, _) => 'Takes the old line away without the new one${times(none)}',
    _ => 'Takes only one side of ${both + none} replaced lines',
  };
}

/// Whether the message must take the focus. The box consumes it.
final _messageRequestProvider = StateProvider<RepoLocation?>((_) => null);

void focusCommitMessage(
  WidgetRef ref,
  RepoLocation repo, {
  bool amend = false,
}) {
  if (amend && ref.read(commitActionProvider).contains(repo.id)) return;
  showView(ref, MainView.changes);
  if (ref.read(repoStatusProvider(repo)).value?.hasConflicts ?? false) return;
  if (amend) {
    ref
        .read(commitDraftsProvider.notifier)
        .change(
          repo.id,
          (draft) => draft.copyWith(amend: !draft.amend),
        );
  }
  ref.read(_messageRequestProvider.notifier).state = repo;
  WidgetsBinding.instance.ensureVisualUpdate();
}

/// Commits, from the shortcut or the palette. From another view it goes to the
/// message in Changes instead: what is committed must be in sight.
void askToCommit(WidgetRef ref, RepoLocation repo, {bool thenPush = false}) {
  final inConflict =
      ref.read(repoStatusProvider(repo)).value?.hasConflicts ?? false;
  if (ref.read(settingsOpenProvider) ||
      ref.read(mainViewProvider) != MainView.changes) {
    focusCommitMessage(ref, repo);
  } else if (inConflict) {
    ref
        .read(actionFeedbackProvider)
        .showActionFailure(
          'Solve the files in conflict before committing.',
          label: 'Commit',
          repo: repo,
        );
  } else {
    final trigger = thenPush
        ? triggerCommitAndPushProvider
        : triggerCommitProvider;
    ref.read(trigger.notifier).state++;
  }
}

/// The next commit as it is being built: its message, the lines it takes and
/// the way to make it.
class CommitBox extends ConsumerStatefulWidget {
  const CommitBox({
    required this.repo,
    required this.landing,
    required this.onHeader,
    required this.onFooter,
    super.key,
  });
  final RepoLocation repo;

  /// The place of the lines, where the others land.
  final GlobalKey landing;
  final ValueChanged<double> onHeader;
  final ValueChanged<double> onFooter;

  @override
  ConsumerState<CommitBox> createState() => _CommitBoxState();
}

class _CommitBoxState extends ConsumerState<CommitBox> {
  _MessageController _message = _MessageController();

  /// Of the field since a commit emptied it; null before.
  FieldHistory? _history;
  final FocusNode _focus = FocusNode(debugLabel: 'commit message');
  String? _messageError;

  CommitDraft get _draft =>
      ref.read(commitDraftsProvider)[widget.repo.id.value] ??
      const CommitDraft();

  String get _shown =>
      _draft.message ??
      ref.read(commitTemplateProvider(widget.repo)).value ??
      '';

  @override
  void initState() {
    super.initState();
    _message
      ..text = _shown
      ..addListener(_onText);
    _focus.addListener(() => setState(() {}));
    ref.listenManual(_messageRequestProvider, fireImmediately: true, (
      _,
      asked,
    ) {
      if (asked != widget.repo) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            asked != widget.repo ||
            ref.read(_messageRequestProvider) != asked) {
          return;
        }
        ref.read(_messageRequestProvider.notifier).state = null;
        _focus.requestFocus();
      });
    });
  }

  @override
  void didUpdateWidget(CommitBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repo == widget.repo) return;
    _messageError = null;
    _forgetHistory();
    _show();
  }

  @override
  void dispose() {
    _message.dispose();
    _history?.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _show() {
    if (_message.text == _shown) return;
    // An undone commit brings its message back, over what a redo of the typing
    // would bring.
    _history == null ? _message.text = _shown : _startOver();
  }

  void _forgetHistory() {
    final history = _history;
    if (history == null) return;
    _history = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => history.dispose());
  }

  /// Shows the draft as it is after a commit or its undo. With another
  /// controller the field forgets what was typed before, and keeps the focus.
  void _startOver() {
    _messageError = null;
    final before = _message;
    _forgetHistory();
    _message = _MessageController()
      ..text = _shown
      ..addListener(_onText);
    _history = FieldHistory(_message);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      before.dispose();
      if (!mounted || _message.selection.isValid) return;
      // With a selection this is where the new history starts.
      _message.selection = TextSelection.collapsed(
        offset: _message.text.length,
      );
    });
    setState(() {});
  }

  void _onText() {
    if (_message.text != _shown) {
      _messageError = null;
      final message = _message.text;
      _change((draft) => draft.copyWith(message: message));
    }
    setState(() {});
  }

  void _change(CommitDraft Function(CommitDraft draft) change) =>
      ref.read(commitDraftsProvider.notifier).change(widget.repo.id, change);

  /// What is taken, whether it has landed or not.
  bool get _hasTaken => ref.read(hasTakenProvider(widget.repo));

  bool get _isCommitting =>
      ref.read(commitActionProvider).contains(widget.repo.id);

  String _taken() => countTaken(
    ref.read(shownFilesProvider(widget.repo)),
    ref.read(stagingProvider(widget.repo)),
  );

  bool get _checkingPublication {
    if (!_draft.amend) return false;
    final status = ref.read(repoStatusProvider(widget.repo));
    final sha = status.value?.headSha;
    return (status.isLoading && !status.hasValue) ||
        (sha != null &&
            ref.read(publishedOnProvider((widget.repo, sha))).isLoading);
  }

  bool get _canCommit =>
      !_isCommitting &&
      !_checkingPublication &&
      (_draft.amend || (_message.text.trim().isNotEmpty && _hasTaken));

  void _invalid(String message) {
    if (!mounted) return;
    setState(() => _messageError = message);
    _focus.requestFocus();
  }

  Future<void> _commit({bool thenPush = false}) async {
    // A shortcut can arrive before the lookup ends. Leave a newly found
    // warning on screen for review instead of committing through it.
    if (!_isCommitting && _checkingPublication) {
      final repo = widget.repo;
      final status = ref.read(repoStatusProvider(repo)).value;
      final head = status?.headSha;
      if (head == null) return;
      final draft = _draft;
      final staging = ref.read(stagingProvider(repo));
      try {
        final remote = await ref.read(publishedOnProvider((repo, head)).future);
        if (remote != null) return;
      } on GitReadException {
        return;
      }
      if (!mounted ||
          widget.repo != repo ||
          ref.read(activeWorkspaceIdProvider) != repo.id ||
          ref.read(repoStatusProvider(repo)).value != status ||
          ref.read(stagingProvider(repo)) != staging ||
          _draft != draft) {
        return;
      }
    }
    // Guards the keyboard path too, not just the disabled button.
    if (!_canCommit) {
      // The button says it already.
      if (_isCommitting || _checkingPublication) return;
      if (_hasTaken) return _invalid('Write a message before committing.');
      ref
          .read(actionFeedbackProvider)
          .showActionFailure(
            'Nothing taken yet: take a line or a file before committing.',
            label: 'Commit',
            repo: widget.repo,
          );
      return;
    }
    await ref
        .read(commitActionProvider.notifier)
        .commit(
          context,
          widget.repo,
          onMessageError: _invalid,
          thenPush: thenPush,
        );
  }

  Future<void> _more(BuildContext anchor) async {
    final chosen = await AppContextMenu.showFor<String>(
      anchor,
      entries: const [
        AppMenuItem(
          value: 'push',
          label: 'Commit and Push',
          icon: Icons.upload,
        ),
      ],
    );
    if (chosen == 'push' && mounted) await _commit(thenPush: true);
  }

  @override
  Widget build(BuildContext context) {
    ref
      ..listen(triggerCommitProvider, (_, _) => unawaited(_commit()))
      ..listen(
        triggerCommitAndPushProvider,
        (_, _) => unawaited(_commit(thenPush: true)),
      )
      ..listen(commitTemplateProvider(widget.repo), (_, _) => _show())
      ..listen(commitDraftsProvider, (before, now) {
        final id = widget.repo.id.value;
        if ((before?[id]?.amend ?? false) != (now[id]?.amend ?? false)) {
          _messageError = null;
        }
        // Only a commit takes a draft away.
        (before?.containsKey(id) ?? false) && !now.containsKey(id)
            ? _startOver()
            : _show();
      })
      ..watch(commitDraftsProvider)
      ..watch(hasTakenProvider(widget.repo));
    final committing = ref.watch(commitActionProvider).contains(widget.repo.id);
    final head = _draft.amend
        ? ref.watch(repoStatusProvider(widget.repo)).value?.headSha
        : null;
    final publication = head == null
        ? null
        : ref.watch(publishedOnProvider((widget.repo, head)));
    final palette = AppPalette.of(context);
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _field(context, committing: committing),
        if (_messageError case final error?)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
              child: Text(
                error,
                style: AppTypography.of(context).body.copyWith(
                  color: palette.accentErr,
                ),
              ),
            ),
          ),
        if (publication != null) PublishedWarning(publication),
        CommitOptions(
          repo: widget.repo,
          draft: _draft,
          onChange: _change,
          subject: _message.text.trimLeft().split('\n').first.trim(),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, room) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.max(
                      0,
                      room.maxHeight - TakenLines.minimumHeight(context) - 1,
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: MeasuredHeight(
                      onHeight: widget.onHeader,
                      child: header,
                    ),
                  ),
                ),
                SizedBox(
                  height: 1,
                  child: ColoredBox(
                    color: _focus.hasFocus
                        ? palette.accentCurrent
                        : palette.border,
                  ),
                ),
                Expanded(
                  key: widget.landing,
                  child: TakenDrag(
                    enabled: _hasTaken && !committing,
                    words: _taken,
                    child: TakenLines(repo: widget.repo),
                  ),
                ),
              ],
            ),
          ),
        ),
        MeasuredHeight(
          onHeight: widget.onFooter,
          child: _footer(context, committing: committing),
        ),
      ],
    );
  }

  Widget _field(BuildContext context, {required bool committing}) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final subject = typography.pageTitle.copyWith(
      fontSize: 19,
      fontWeight: FontWeight.w600,
      height: 1.25,
      color: palette.fg0,
    );
    _message.body = typography.body.copyWith(
      color: palette.fg2,
      fontWeight: FontWeight.w400,
      fontVariations: const [FontVariation('wght', 400)],
      height: 1.45,
    );
    final kept = _draft.amend
        ? ref.watch(headSubjectProvider(widget.repo)).value
        : null;
    final hint = kept == null || kept.isEmpty
        ? 'What does this commit do?'
        : 'Left empty, it keeps “$kept”';
    final keys = ref.watch(appSettingsProvider.select((s) => s.keybindings));
    return CallbackShortcuts(
      bindings: {
        ?keys['commit']: () => unawaited(_commit()),
        ?keys['commitAndPush']: () => unawaited(_commit(thenPush: true)),
      },
      child: TextField(
        controller: _message,
        undoController: _history,
        focusNode: _focus,
        readOnly: committing,
        maxLines: 4,
        minLines: 1,
        style: subject,
        strutStyle: StrutStyle.disabled,
        cursorColor: palette.accentCurrent,
        keyboardType: TextInputType.multiline,
        decoration: InputDecoration(
          isCollapsed: true,
          contentPadding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
          hintText: _messageError == null ? hint : 'Commit title',
          hintMaxLines: 2,
          hintStyle: subject.copyWith(
            color: palette.fg2,
            fontWeight: FontWeight.w400,
            fontVariations: const [FontVariation('wght', 400)],
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
        ),
      ),
    );
  }

  Widget _footer(BuildContext context, {required bool committing}) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).body.copyWith(color: palette.fg2);
    final enabled = _canCommit;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 12, 14),
      child: Row(
        children: [
          Expanded(
            child: Consumer(
              builder: (context, ref, _) {
                final files = ref.watch(shownFilesProvider(widget.repo));
                final staging = ref.watch(stagingProvider(widget.repo));
                final half = halvesTaken(files, staging);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      countTaken(files, staging),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                    if (half != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          half,
                          style: style.copyWith(color: palette.accentWarn),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(width: 10),
          _CommitButton(
            label: committing
                ? 'Committing…'
                : _draft.amend
                ? 'Amend'
                : 'Commit',
            isReady:
                enabled &&
                ref.watch(openAdditionProvider(widget.repo.id)) == null,
            // What is missing is said by the click too.
            onTap: committing || _checkingPublication
                ? null
                : () => unawaited(_commit()),
          ),
          Builder(
            builder: (anchor) => AppIconButton(
              icon: Icons.expand_more,
              tooltip: 'Commit and Push',
              onPressed: enabled ? () => unawaited(_more(anchor)) : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// Draws the first line of the message as its title and the rest as a text.
class _MessageController extends TextEditingController {
  TextStyle? body;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    required bool withComposing,
    TextStyle? style,
  }) {
    final end = text.indexOf('\n');
    if (end < 0 || (withComposing && value.isComposingRangeValid)) {
      return super.buildTextSpan(
        context: context,
        withComposing: withComposing,
        style: style,
      );
    }
    return TextSpan(
      style: style,
      children: [
        TextSpan(text: text.substring(0, end + 1)),
        TextSpan(text: text.substring(end + 1), style: body),
      ],
    );
  }
}

class _CommitButton extends StatelessWidget {
  const _CommitButton({
    required this.label,
    required this.isReady,
    required this.onTap,
  });
  final String label;
  final bool isReady;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Magnetic(
      enabled: isReady,
      child: AppInteractiveSurface(
        onTap: onTap,
        semanticLabel: label,
        alignment: null,
        baseColor: isReady ? palette.accentCurrent : palette.bg3,
        hoverColor: Color.alphaBlend(
          palette.interactionHover,
          isReady ? palette.accentCurrent : palette.bg3,
        ),
        foregroundColor: isReady ? palette.onAccentCurrent : palette.fg2,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: (context, visual) => MagneticLabel(
          child: Text(
            label,
            maxLines: 1,
            style: AppTypography.of(context).bodyStrong.copyWith(
              color: isReady ? palette.onAccentCurrent : palette.fg2,
            ),
          ),
        ),
      ),
    );
  }
}
