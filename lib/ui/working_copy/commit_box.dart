import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/flight.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

final _identityProvider = FutureProvider.autoDispose
    .family<({String? name, String? email}), RepoLocation>(
      (ref, repo) => ref.read(gitIdentityServiceProvider).readEffective(repo),
    );

/// The first line of the message of the last commit.
final _headSubjectProvider = FutureProvider.autoDispose
    .family<String?, RepoLocation>((ref, repo) async {
      final head = (await ref.watch(repoStatusProvider(repo).future)).headSha;
      if (head == null) return null;
      final message = await ref
          .watch(gitReadOperationsProvider)
          .getCommitFullMessage(repo, head);
      return message?.trim().split('\n').first;
    });

/// The next commit as it is being built: its message, the lines it takes and
/// the way to make it.
class CommitBox extends ConsumerStatefulWidget {
  const CommitBox({
    required this.repo,
    required this.files,
    required this.inFlight,
    required this.landing,
    super.key,
  });
  final RepoLocation repo;
  final List<SheetFile> files;

  /// Taken already, but still on their way here.
  final Set<InFlight> inFlight;

  /// The place of the lines, where the others land.
  final GlobalKey landing;

  @override
  ConsumerState<CommitBox> createState() => _CommitBoxState();
}

class _CommitBoxState extends ConsumerState<CommitBox> {
  final _MessageController _message = _MessageController();
  final FocusNode _focus = FocusNode(debugLabel: 'commit message');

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
  }

  @override
  void didUpdateWidget(CommitBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repo != widget.repo) _show();
  }

  @override
  void dispose() {
    _message.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _show() {
    if (_message.text != _shown) _message.text = _shown;
  }

  void _onText() {
    if (_message.text != _shown) {
      final message = _message.text;
      _change((draft) => draft.copyWith(message: message));
    }
    setState(() {});
  }

  void _change(CommitDraft Function(CommitDraft draft) change) =>
      ref.read(commitDraftsProvider.notifier).change(widget.repo.id, change);

  /// What is taken, whether it has landed or not.
  bool get _hasTaken {
    final staging = ref.read(stagingProvider(widget.repo));
    return widget.files.any((file) => staging.takes(file) != false);
  }

  bool get _canCommit =>
      !ref.read(commitActionProvider).contains(widget.repo.id) &&
      (_draft.amend || (_message.text.trim().isNotEmpty && _hasTaken));

  Future<void> _commit({bool thenPush = false}) async {
    // Guards the keyboard path too, not just the disabled button.
    if (!_canCommit) return;
    await ref
        .read(commitActionProvider.notifier)
        .commit(context, widget.repo, thenPush: thenPush);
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
      ..listen(commitDraftsProvider, (_, _) => _show())
      ..watch(commitDraftsProvider);
    final staging = ref.watch(stagingProvider(widget.repo));
    final committing = ref.watch(commitActionProvider).contains(widget.repo.id);
    final palette = AppPalette.of(context);
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.max(84, constraints.maxHeight * .4),
            ),
            child: _field(context, committing: committing),
          ),
          _options(context),
          SizedBox(
            height: 1,
            child: ColoredBox(
              color: _focus.hasFocus ? palette.accentCurrent : palette.border,
            ),
          ),
          Expanded(
            key: widget.landing,
            child: _TakenLines(
              files: widget.files,
              staging: staging,
              inFlight: widget.inFlight,
            ),
          ),
          _footer(context, staging, committing: committing),
        ],
      ),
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
        ? ref.watch(_headSubjectProvider(widget.repo)).value
        : null;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
            unawaited(_commit()),
      },
      child: TextField(
        controller: _message,
        focusNode: _focus,
        readOnly: committing,
        maxLines: null,
        minLines: 2,
        style: subject,
        strutStyle: StrutStyle.disabled,
        cursorColor: palette.accentCurrent,
        keyboardType: TextInputType.multiline,
        decoration: InputDecoration(
          isCollapsed: true,
          contentPadding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
          hintText: kept == null || kept.isEmpty
              ? 'What does this commit do?'
              : 'Left empty, it keeps “$kept”',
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

  Widget _options(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final draft = _draft;
    final signOff = draft.signOff ?? settings.commitSignoffDefault;
    final sign = draft.sign ?? settings.gpgSignByDefault;
    final palette = AppPalette.of(context);
    final meta = AppTypography.of(context).meta.copyWith(color: palette.fg2);
    final identity = ref.watch(_identityProvider(widget.repo)).value;
    final length = _message.text.trimLeft().split('\n').first.trim().length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 14, 8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 2,
        runSpacing: 2,
        children: [
          _Option(
            label: 'Amend',
            tooltip: 'Put the changes into the last commit',
            on: draft.amend,
            onTap: () =>
                _change((draft) => draft.copyWith(amend: !draft.amend)),
          ),
          _Option(
            label: 'Sign-off',
            tooltip: 'Add a line that says who signs it off',
            on: signOff,
            onTap: () => _change((draft) => draft.copyWith(signOff: !signOff)),
          ),
          _Option(
            label: 'Sign',
            tooltip: 'Sign with the GPG key',
            on: sign,
            onTap: () => _change((draft) => draft.copyWith(sign: !sign)),
          ),
          if (identity?.name case final name?)
            Tooltip(
              message: 'Committing as $name <${identity?.email ?? ''}>',
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AuthorAvatar(name: name, email: identity?.email ?? ''),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 96),
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: meta,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (length > 50)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                'First line: $length characters, 50 read better',
                style: length > 72
                    ? meta.copyWith(color: palette.accentErr)
                    : meta,
              ),
            ),
        ],
      ),
    );
  }

  Widget _footer(
    BuildContext context,
    StagingState staging, {
    required bool committing,
  }) {
    final palette = AppPalette.of(context);
    final style = AppTypography.of(context).body.copyWith(color: palette.fg2);
    final enabled = _canCommit;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 12, 14),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _countTaken(staging),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 10),
          _CommitButton(
            label: committing
                ? 'Committing…'
                : _draft.amend
                ? 'Amend'
                : 'Commit',
            onTap: enabled ? () => unawaited(_commit()) : null,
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

  String _countTaken(StagingState staging) {
    var lines = 0;
    var files = 0;
    for (final file in widget.files) {
      if (widget.inFlight.contains((file.path, null))) continue;
      if (file.changes.isEmpty) {
        if (staging.takes(file) != false) files++;
        continue;
      }
      lines += _landed(file, staging, widget.inFlight).length;
    }
    return switch ((lines, files)) {
      (0, 0) => 'Nothing taken yet',
      (_, 0) => '${countLines(lines)} taken',
      (0, 1) => '1 file taken',
      (0, _) => '$files files taken',
      (_, 1) => '${countLines(lines)} and 1 more file taken',
      _ => '${countLines(lines)} and $files more files taken',
    };
  }
}

Iterable<SheetLine> _landed(
  SheetFile file,
  StagingState staging,
  Set<InFlight> inFlight,
) => file.changes.where(
  (line) =>
      staging.isTaken(file, line) && !inFlight.contains((file.path, line.line)),
);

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

class _Option extends StatelessWidget {
  const _Option({
    required this.label,
    required this.tooltip,
    required this.on,
    required this.onTap,
  });
  final String label;
  final String tooltip;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppInteractiveSurface(
      onTap: onTap,
      tooltip: tooltip,
      semanticLabel: label,
      selected: on,
      selectedColor: Colors.transparent,
      alignment: null,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: (context, visual) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            on ? Icons.check_box : Icons.check_box_outline_blank,
            size: 14,
            color: on ? palette.accentCurrent : palette.fg2,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: AppTypography.of(
              context,
            ).body.copyWith(color: on ? palette.fg0 : palette.fg2),
          ),
        ],
      ),
    );
  }
}

class _CommitButton extends StatelessWidget {
  const _CommitButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Magnetic(
      enabled: onTap != null,
      builder: (context, shift) => AppInteractiveSurface(
        onTap: onTap,
        semanticLabel: label,
        alignment: null,
        baseColor: onTap == null ? palette.bg3 : palette.accentCurrent,
        hoverColor: Color.alphaBlend(
          palette.interactionHover,
          palette.accentCurrent,
        ),
        foregroundColor: palette.onAccentCurrent,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: (context, visual) => Transform.translate(
          offset: shift,
          child: Text(
            label,
            maxLines: 1,
            style: AppTypography.of(context).bodyStrong.copyWith(
              color: onTap == null ? palette.fg2 : palette.onAccentCurrent,
            ),
          ),
        ),
      ),
    );
  }
}

/// The lines taken, under the name of their file.
class _TakenLines extends StatelessWidget {
  const _TakenLines({
    required this.files,
    required this.staging,
    required this.inFlight,
  });
  final List<SheetFile> files;
  final StagingState staging;
  final Set<InFlight> inFlight;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final rows = <({SheetFile file, int count, DiffLine? line})>[];
    for (final file in files) {
      if (inFlight.contains((file.path, null))) continue;
      final lines = _landed(file, staging, inFlight).toList();
      final noLines = file.changes.isEmpty && staging.takes(file) != false;
      if (lines.isEmpty && !noLines) continue;
      rows
        ..add((file: file, count: lines.length, line: null))
        ..addAll([
          for (final line in lines)
            (file: file, count: lines.length, line: line.line),
        ]);
    }
    if (rows.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(
            inFlight.isEmpty && files.isNotEmpty
                ? 'Click a line on the left, and it comes here.'
                : '',
            textAlign: TextAlign.center,
            style: typography.body.copyWith(color: palette.fg2),
          ),
        ),
      );
    }
    final code = typography.mono.copyWith(fontSize: 11, height: 1.45);
    final lineHeight = math.max(18, DiffMetrics.heightOf(context, code) + 2);
    final nameHeight =
        DiffMetrics.heightOf(context, typography.bodyStrong) + 14;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: rows.length,
      itemExtentBuilder: (index, _) => index >= rows.length
          ? null
          : rows[index].line == null
          ? nameHeight
          : lineHeight.toDouble(),
      itemBuilder: (context, index) {
        final (:file, :count, :line) = rows[index];
        if (line != null) return _codeRow(line, code, palette);
        return Padding(
          padding: const EdgeInsets.fromLTRB(18, 9, 18, 3),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  file.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: typography.bodyStrong.copyWith(color: palette.fg0),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                count == 0 ? 'whole file' : countLines(count),
                style: typography.body.copyWith(color: palette.fg2),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _codeRow(DiffLine line, TextStyle code, AppPalette palette) {
    final added = line.kind == DiffLineKind.addition;
    final text = line.content.length > longDiffLine
        ? line.content.substring(0, longDiffLine)
        : line.content;
    return ColoredBox(
      color: added ? palette.addedBg : palette.removedBg,
      child: Padding(
        padding: const EdgeInsets.only(left: 18),
        child: Text(
          '${added ? '+' : '-'}  $text',
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: code.copyWith(color: palette.fg0),
        ),
      ),
    );
  }
}
