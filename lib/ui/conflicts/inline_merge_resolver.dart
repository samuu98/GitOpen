import 'dart:async';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// In-place 3-way merge resolver for a single conflicted file.
///
/// Reads the working-tree file (with conflict markers), parses it with
/// [MergeConflictParser], and renders each conflict region with a choice per
/// side. Plain regions are shown as read-only context. Saving writes the
/// resolved file, as long as nothing else changed it, then stages the path so
/// git considers the conflict resolved — at which point [onResolved] fires.
///
/// When the file has nothing to resolve here, or cannot be written back as it
/// was, it says why and offers an "Open external editor" action that calls
/// [onOpenExternal].
///
/// This widget owns no chrome: it renders a bare [Column] sized to its content
/// (capped + internally scrollable) so it can sit inline inside a card, a
/// dialog, or a panel.
class InlineMergeResolver extends ConsumerStatefulWidget {
  const InlineMergeResolver({
    required this.repo,
    required this.relativePath,
    required this.sides,
    required this.onResolved,
    required this.onOpenExternal,
    this.hasBothSides = true,
    super.key,
  });

  final RepoLocation repo;
  final String relativePath;
  final ConflictSides sides;

  /// False when a side has no file here.
  final bool hasBothSides;

  /// Called after the resolved file is written and staged.
  final VoidCallback onResolved;

  /// Called when the user asks to edit the file in the external editor instead
  /// (offered both as a manual action and as the fallback when there is nothing
  /// to resolve in the app).
  final VoidCallback onOpenExternal;

  @override
  ConsumerState<InlineMergeResolver> createState() =>
      _InlineMergeResolverState();
}

class _InlineMergeResolverState extends ConsumerState<InlineMergeResolver> {
  late final AppLifecycleListener _lifecycle;

  /// What the file held when [_segments] was read from it.
  Uint8List? _bytes;
  ConflictText? _text;
  int _markerSize = 7;
  List<Segment> _segments = const [];
  bool _loaded = false;

  /// Why the file cannot be edited here.
  String? _refusal;

  /// Choice per conflict, keyed by the conflict's index within the segment
  /// list (matching the contract of [assembleResolution]).
  Map<int, Choice> _choices = {};

  bool _saving = false;
  String? _error;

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
  /// choices on conflicts that did not change stay.
  Future<void> _read() async {
    final git = ref.read(gitReadOperationsProvider);
    final Uint8List? bytes;
    final int markerSize;
    try {
      bytes = await git.readWorkingFile(widget.repo, widget.relativePath);
      markerSize = await git.conflictMarkerSize(
        widget.repo,
        widget.relativePath,
      );
    } on GitReadException catch (error) {
      if (!mounted) return;
      final message = 'Could not read file: ${error.message}';
      setState(() => _loaded ? _error = message : _refusal = message);
      return;
    }
    if (!mounted || _saving) return;
    if (_loaded && const ListEquality<int>().equals(bytes, _bytes)) return;
    ConflictText? text;
    String? refusal;
    if (bytes == null) {
      refusal = 'There is no file to edit on disk.';
    } else {
      try {
        text = ConflictText.decode(bytes);
      } on FormatException catch (error) {
        refusal = error.message;
      }
    }
    final segments = text == null
        ? const <Segment>[]
        : MergeConflictParser(markerSize: markerSize).parse(text.text);
    setState(() {
      _error = _loaded
          ? 'File changed on disk. It was read again: check your choices.'
          : null;
      _choices = carryChoices(_segments, _choices, segments);
      _segments = segments;
      _bytes = bytes;
      _text = text;
      _markerSize = markerSize;
      _refusal = refusal;
      _loaded = true;
    });
  }

  /// Indices (into the segment list) of every conflict, in document order.
  List<int> get _conflictIndices => [
    for (var i = 0; i < _segments.length; i++)
      if (_segments[i] is ConflictSegment) i,
  ];

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final read = ref.read(gitReadOperationsProvider);
    final write = ref.read(gitWriteOperationsProvider);
    var resolved = _text!.encode(assembleResolution(_segments, _choices));
    if (lastSideWritten(_segments, _choices) case final last?) {
      final side = await read.readConflictSide(
        widget.repo,
        widget.relativePath,
        ours: last == Choice.ours,
      );
      if (side != null) resolved = withoutAddedNewline(resolved, side);
    }
    switch (await write.writeWorkingFile(
      widget.repo,
      widget.relativePath,
      resolved,
      expected: _bytes,
    )) {
      case GitFailure(:final message):
        if (!mounted) return;
        setState(() {
          _saving = false;
          _error = 'Failed to write file: $message';
        });
        return;
      case GitSuccess(value: false):
        if (!mounted) return;
        setState(() => _saving = false);
        return _read();
      case GitSuccess():
        _bytes = resolved;
    }
    if (countConflictMarkers(resolved, _markerSize) > 0) {
      // A side had a conflict of its own: it is next.
      if (!mounted) return;
      setState(() => _saving = _loaded = false);
      return _read();
    }
    final stageResult = await write.stageFiles(widget.repo, [
      widget.relativePath,
    ]);
    if (!mounted) return;
    if (stageResult case GitFailure(:final message)) {
      setState(() {
        _saving = false;
        _error = 'Saved, but failed to stage: $message';
      });
      return;
    }
    setState(() => _saving = false);
    widget.onResolved();
  }

  /// Why there is nothing to resolve in the app.
  String get _nothingHere =>
      _refusal ??
      (widget.hasBothSides
          ? 'No conflict markers were found in this file. It may already be '
                'resolved: mark it resolved, or open it in the external '
                'editor.'
          : 'Keep the file as it is on disk, or delete it. To change it '
                'first, open it in the external editor.');

  Widget _errorRow(AppPalette palette) => Row(
    children: [
      Icon(Icons.error_outline, size: 14, color: palette.accentErr),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          _error!,
          style: TextStyle(color: palette.accentErr, fontSize: 12),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    if (!_loaded && _refusal == null) {
      return SizedBox(
        height: 80,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.fg3,
            ),
          ),
        ),
      );
    }
    final conflictIndices = _conflictIndices;

    // Graceful fallback: nothing to resolve in-app.
    if (conflictIndices.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) ...[
            _errorRow(palette),
            const SizedBox(height: 8),
          ],
          _Message(
            icon: Icons.info_outline,
            color: palette.accentRemote,
            text: _nothingHere,
            palette: palette,
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton.secondary(
              label: 'Open external editor',
              onPressed: widget.onOpenExternal,
            ),
          ),
        ],
      );
    }

    final resolvedCount = conflictIndices.where(_choices.containsKey).length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            '$resolvedCount of ${conflictIndices.length} '
            'conflict${conflictIndices.length == 1 ? '' : 's'} resolved',
            style: TextStyle(color: palette.fg2, fontSize: 12),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < _segments.length; i++)
                  _segmentView(i, _segments[i], palette),
              ],
            ),
          ),
        ),
        if (_error != null) ...[const SizedBox(height: 8), _errorRow(palette)],
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          runSpacing: 6,
          children: [
            AppButton.secondary(
              label: 'Open external editor',
              onPressed: _saving ? null : widget.onOpenExternal,
            ),
            AppButton.primary(
              label: 'Save resolution',
              onPressed: _saving || resolvedCount < conflictIndices.length
                  ? null
                  : _save,
            ),
          ],
        ),
      ],
    );
  }

  Widget _segmentView(int index, Segment seg, AppPalette palette) {
    return switch (seg) {
      PlainSegment(:final text) => _PlainView(text: text, palette: palette),
      ConflictSegment() => _ConflictView(
        segment: seg,
        sides: widget.sides,
        choice: _choices[index],
        palette: palette,
        onChoose: (c) => setState(() => _choices[index] = c),
      ),
    };
  }
}

class _PlainView extends StatelessWidget {
  const _PlainView({required this.text, required this.palette});
  final String text;
  final AppPalette palette;

  @override
  Widget build(BuildContext context) {
    // Trailing newline produces an empty visual line; trim only the final one
    // for display so context regions don't add a blank gap.
    final display = text.endsWith('\n')
        ? text.substring(0, text.length - 1)
        : text;
    if (display.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Text(
        display,
        style: TextStyle(
          color: palette.fg2,
          fontSize: 12,
          fontFamily: 'monospace',
          height: 1.35,
        ),
      ),
    );
  }
}

class _ConflictView extends StatelessWidget {
  const _ConflictView({
    required this.segment,
    required this.sides,
    required this.choice,
    required this.palette,
    required this.onChoose,
  });

  final ConflictSegment segment;
  final ConflictSides sides;
  final Choice? choice;
  final AppPalette palette;
  final ValueChanged<Choice> onChoose;

  @override
  Widget build(BuildContext context) {
    final ours = shortSideName(sides.ours.phrase);
    final theirs = shortSideName(sides.theirs.phrase);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border.all(
          color: choice == null ? palette.accentTag : palette.accentCurrent,
        ),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SidePane(
            label: sides.ours.label,
            body: segment.ours,
            accent: palette.accentCurrent,
            palette: palette,
            highlighted:
                choice == Choice.ours ||
                choice == Choice.both ||
                choice == Choice.bothReversed,
          ),
          if (segment.base != null)
            _SidePane(
              label: segment.baseLabel.isEmpty
                  ? 'Base'
                  : 'Base (${segment.baseLabel})',
              body: segment.base!,
              accent: palette.fg3,
              palette: palette,
              highlighted: false,
            ),
          _SidePane(
            label: sides.theirs.label,
            body: segment.theirs,
            accent: palette.accentRemote,
            palette: palette,
            highlighted:
                choice == Choice.theirs ||
                choice == Choice.both ||
                choice == Choice.bothReversed,
          ),
          Divider(height: 1, thickness: 1, color: palette.border),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _ChoiceChip(
                  label: 'Use $ours',
                  selected: choice == Choice.ours,
                  palette: palette,
                  onTap: () => onChoose(Choice.ours),
                ),
                _ChoiceChip(
                  label: 'Use $theirs',
                  selected: choice == Choice.theirs,
                  palette: palette,
                  onTap: () => onChoose(Choice.theirs),
                ),
                _ChoiceChip(
                  label: 'Use both',
                  selected: choice == Choice.both,
                  palette: palette,
                  onTap: () => onChoose(Choice.both),
                ),
                _ChoiceChip(
                  label: 'Both ($theirs first)',
                  selected: choice == Choice.bothReversed,
                  palette: palette,
                  onTap: () => onChoose(Choice.bothReversed),
                ),
                if (choice != null) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.check_circle,
                    size: 15,
                    color: palette.accentCurrent,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SidePane extends StatelessWidget {
  const _SidePane({
    required this.label,
    required this.body,
    required this.accent,
    required this.palette,
    required this.highlighted,
  });

  final String label;
  final String body;
  final Color accent;
  final AppPalette palette;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final display = body.endsWith('\n')
        ? body.substring(0, body.length - 1)
        : body;
    return Container(
      width: double.infinity,
      color: highlighted ? accent.withValues(alpha: 0.10) : null,
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SelectableText(
            display.isEmpty ? '(empty)' : display,
            style: TextStyle(
              color: display.isEmpty ? palette.fg3 : palette.fg0,
              fontSize: 12,
              fontFamily: 'monospace',
              height: 1.35,
              fontStyle: display.isEmpty ? FontStyle.italic : FontStyle.normal,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceChip extends StatelessWidget {
  const _ChoiceChip({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final AppPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          excludeFromSemantics: true,
          borderRadius: BorderRadius.circular(5),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: selected ? palette.accentCurrent : palette.bg3,
              border: Border.all(
                color: selected ? palette.accentCurrent : palette.borderStrong,
              ),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? palette.onAccentCurrent : palette.fg1,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.color,
    required this.text,
    required this.palette,
  });

  final IconData icon;
  final Color color;
  final String text;
  final AppPalette palette;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: palette.fg1, fontSize: 12.5, height: 1.4),
          ),
        ),
      ],
    );
  }
}
