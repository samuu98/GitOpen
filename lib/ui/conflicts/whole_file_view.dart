import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/common/code_lines.dart';
import 'package:gitopen/ui/common/selectable_lines.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/conflict_words.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

typedef _SideKey = ({RepoLocation repo, String path, bool ours, String? id});

/// What a side has at a path, as committed. The key names the object, so that
/// the next stop of a rebase on the same path reads again.
final _sideBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, _SideKey>(
      (ref, key) => ref
          .watch(gitReadOperationsProvider)
          .readConflictSide(key.repo, key.path, ours: key.ours),
      retry: (_, _) => null,
    );

/// A conflict to resolve with the file as a whole: a side has none, or there
/// is no text of both to put together.
class WholeFileView extends StatelessWidget {
  const WholeFileView({
    required this.repo,
    required this.entry,
    required this.ours,
    required this.theirs,
    required this.choice,
    required this.onChoose,
    required this.stacked,
    required this.height,
    super.key,
  });

  final RepoLocation repo;
  final WorkingFileEntry entry;
  final SideLook ours;
  final SideLook theirs;
  final WholeFileChoice? choice;

  /// Null while the choice is being carried out.
  final ValueChanged<WholeFileChoice>? onChoose;
  final bool stacked;

  /// Room for the whole conflict view.
  final double height;

  static const _leastPreview = 180.0;

  UnmergedKind get _kind => entry.unmerged ?? UnmergedKind.bothModified;

  /// Whether what is on disk is a choice of its own, and not one of the sides.
  bool get _diskIsApart =>
      _kind.hasBothSides || _kind == UnmergedKind.bothDeleted;

  String get _result {
    final ours = choice == WholeFileChoice.ours;
    return switch (choice) {
      null => 'Keep one of the two above',
      WholeFileChoice.disk =>
        _kind.hasBothSides
            ? 'The file stays as it is on disk'
            : 'The file is kept, although both sides deleted it',
      _ when !sideHasFile(_kind, ours: ours) => 'The file is deleted',
      _ when _kind.hasBothSides =>
        'All of it comes from ${(ours ? this.ours : theirs).side.phrase}',
      _ => 'The file stays, as it is on disk',
    };
  }

  Widget _card(BuildContext context, SideLook look, {required bool ours}) {
    final own = ours ? WholeFileChoice.ours : WholeFileChoice.theirs;
    final content = SideContent.of(entry, ours: ours);
    // When neither side has the file there is one thing to keep: that.
    final kept = _kind == UnmergedKind.bothDeleted
        ? choice != null && choice != WholeFileChoice.disk
        : choice == own;
    final preview = _SidePreview(
      // The rest is for the header, the result and the footer.
      height: math.max(_leastPreview, height * 0.55),
      side: (
        repo: repo,
        path: entry.path,
        ours: ours,
        id: ours ? entry.stages?.ours.id : entry.stages?.theirs.id,
      ),
      content: content,
      deleted:
          _kind != UnmergedKind.addedByUs && _kind != UnmergedKind.addedByThem,
    );
    return ConflictSideCard(
      look: look,
      kept: kept,
      tooltip: content == SideContent.nothing
          ? 'Delete the file (Alt+${ours ? 1 : 2})'
          : 'Keep the file of ${look.side.phrase} (Alt+${ours ? 1 : 2})',
      onKeep: switch (onChoose) {
        null => null,
        final choose => () => choose(own),
      },
      child: preview,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final cards = ConflictCards(
      stacked: stacked,
      cards: [
        _card(context, ours, ours: true),
        _card(context, theirs, ours: false),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: spacing.md,
      children: [
        cards,
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: spacing.md,
            vertical: spacing.sm,
          ),
          decoration: BoxDecoration(
            borderRadius: AppRadii.of(context).panelRadius,
            border: Border.all(color: palette.borderStrong, width: 1.5),
          ),
          child: Wrap(
            spacing: spacing.md,
            runSpacing: spacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Result',
                style: typography.bodyStrong.copyWith(color: palette.fg0),
              ),
              Text(
                _result,
                style: typography.body.copyWith(color: palette.fg2),
              ),
              if (_diskIsApart)
                AppButton(
                  compact: true,
                  selected: choice == WholeFileChoice.disk,
                  label: _kind.hasBothSides
                      ? 'Use the file on disk'
                      : 'Keep the file',
                  onPressed: onChoose == null
                      ? null
                      : () => onChoose!(WholeFileChoice.disk),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What a side has at the path.
class _SidePreview extends ConsumerWidget {
  const _SidePreview({
    required this.height,
    required this.side,
    required this.content,
    required this.deleted,
  });

  /// The most it takes.
  final double height;
  final _SideKey side;
  final SideContent content;

  /// Whether a side without the file had it before.
  final bool deleted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (content == SideContent.nothing) {
      return _Words(
        icon: Icons.remove_circle_outline,
        text: deleted ? 'Deleted here' : 'No file with this name here',
      );
    }
    if (content == SideContent.submodule) {
      final id = side.id;
      return _Words(
        icon: Icons.folder_copy_outlined,
        text: id == null
            ? 'Submodule'
            : 'Submodule at commit ${id.substring(0, math.min(7, id.length))}',
      );
    }
    final bytes = ref.watch(_sideBytesProvider(side));
    return switch (bytes) {
      AsyncData(:final value?) => _file(context, value),
      AsyncData() || AsyncError() => const _Words(
        icon: Icons.help_outline,
        text: 'What this side has cannot be read',
      ),
      _ => const _Words(text: 'Reading…'),
    };
  }

  Widget _file(BuildContext context, Uint8List bytes) {
    if (content == SideContent.link) {
      return _Words(
        icon: Icons.link,
        text: 'Link to ${utf8.decode(bytes, allowMalformed: true)}',
      );
    }
    final size = formatBytes(bytes.length);
    final mode = content == SideContent.executable ? ', can be run' : '';
    if (isImagePath(side.path)) {
      return _Picture(bytes: bytes, size: size, height: height);
    }
    final String text;
    try {
      if (bytes.contains(0)) throw const FormatException();
      text = ConflictText.decode(bytes).text;
    } on FormatException {
      return _Words(
        icon: Icons.insert_drive_file_outlined,
        text: 'Not a text file, $size$mode',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (content == SideContent.executable)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppSpacing.of(context).md,
            ),
            child: Text(
              'Can be run',
              style: AppTypography.of(
                context,
              ).meta.copyWith(color: AppPalette.of(context).fg2),
            ),
          ),
        _TextPreview(text: text, height: height),
      ],
    );
  }
}

class _TextPreview extends StatefulWidget {
  const _TextPreview({required this.text, required this.height});
  final String text;
  final double height;

  @override
  State<_TextPreview> createState() => _TextPreviewState();
}

class _TextPreviewState extends State<_TextPreview> {
  late final ResultBlock _block = ResultBlock(splitLines(widget.text));
  late final _lines = [for (final line in _block.lines) withoutEnding(line)];

  @override
  Widget build(BuildContext context) {
    final metrics = CodeMetrics.of(context);
    final lines = _lines;
    if (lines.isEmpty) return const _Words(text: 'An empty file');
    return SizedBox(
      height: math.min(widget.height, lines.length * metrics.rowHeight),
      child: SelectableLines(
        lines: lines,
        child: CodeScroll(
          width: metrics.widthOf(_block.cells),
          slivers: [
            SliverFixedExtentList.builder(
              itemExtent: metrics.rowHeight,
              itemCount: lines.length,
              itemBuilder: (context, i) => SelectableLine(
                index: i,
                child: CodeRow(
                  metrics: metrics,
                  number: i + 1,
                  text: lines[i],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({
    required this.bytes,
    required this.size,
    required this.height,
  });
  static const _most = 320.0;
  final Uint8List bytes;
  final String size;
  final double height;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return Column(
      children: [
        SizedBox(
          height: math.min(height, _most),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: spacing.md),
            child: Image.memory(
              bytes,
              fit: BoxFit.scaleDown,
              gaplessPlayback: true,
              errorBuilder: (context, _, _) => const _Words(
                icon: Icons.broken_image_outlined,
                text: 'This image cannot be shown',
              ),
            ),
          ),
        ),
        SizedBox(height: spacing.sm),
        Text(
          size,
          style: AppTypography.of(
            context,
          ).meta.copyWith(color: AppPalette.of(context).fg2),
        ),
      ],
    );
  }
}

class _Words extends StatelessWidget {
  const _Words({required this.text, this.icon});
  final IconData? icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final palette = AppPalette.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: spacing.md,
        vertical: spacing.lg,
      ),
      child: Row(
        children: [
          if (icon case final icon?) ...[
            Icon(icon, size: spacing.detailIndicatorSize, color: palette.fg2),
            SizedBox(width: spacing.sm),
          ],
          Expanded(
            child: Text(
              text,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg0),
            ),
          ),
        ],
      ),
    );
  }
}
