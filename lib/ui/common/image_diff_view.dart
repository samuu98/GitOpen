import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final _fileBytesProvider = FutureProvider.family
    .autoDispose<
      FileContent,
      ({RepoLocation repo, FileRevision revision, String path})
    >(
      (ref, key) => ref
          .watch(gitReadOperationsProvider)
          .getFileBytes(key.repo, key.revision, key.path),
    );

/// Old/new side-by-side preview for a binary image file: checkerboard
/// backdrop, byte-size + pixel-dimension labels, explicit states for a
/// missing side and for files over the preview size cap.
class ImageDiffView extends StatelessWidget {
  const ImageDiffView({
    required this.repo,
    required this.oldPath,
    required this.newPath,
    required this.oldRevision,
    required this.newRevision,
    super.key,
  });
  final RepoLocation repo;
  final String oldPath;
  final String newPath;
  final FileRevision oldRevision;
  final FileRevision newRevision;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.all(spacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _ImageSide(
              label: 'Old',
              repo: repo,
              path: oldPath,
              revision: oldRevision,
            ),
          ),
          SizedBox(width: spacing.md),
          Expanded(
            child: _ImageSide(
              label: 'New',
              repo: repo,
              path: newPath,
              revision: newRevision,
            ),
          ),
        ],
      ),
    );
  }
}

class _ImageSide extends ConsumerWidget {
  const _ImageSide({
    required this.label,
    required this.repo,
    required this.path,
    required this.revision,
  });
  final String label;
  final RepoLocation repo;
  final String path;
  final FileRevision revision;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final async = ref.watch(
      _fileBytesProvider((repo: repo, revision: revision, path: path)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: typography.bodyStrong.copyWith(color: palette.fg2),
        ),
        SizedBox(height: spacing.xs),
        async.when(
          loading: () => Padding(
            padding: EdgeInsets.all(spacing.xl),
            child: const AppLoadingState.detail(),
          ),
          error: (e, _) => Text(
            errorSentence(e),
            style: typography.meta.copyWith(color: palette.accentErr),
          ),
          data: (content) => _body(context, content),
        ),
      ],
    );
  }

  Widget _body(BuildContext context, FileContent content) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    if (!content.exists) {
      return Text(
        'Not present',
        style: typography.meta.copyWith(color: palette.fg2),
      );
    }
    if (content.tooLarge) {
      return Text(
        'Too large to preview (${formatBytes(content.sizeBytes)})',
        style: typography.meta.copyWith(color: palette.fg2),
      );
    }
    final bytes = content.bytes!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: palette.border),
            borderRadius: AppRadii.of(context).controlRadius,
          ),
          clipBehavior: Clip.antiAlias,
          child: CustomPaint(
            painter: _CheckerboardPainter(
              light: palette.bg2,
              dark: palette.bg4,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
          ),
        ),
        SizedBox(height: spacing.xxs),
        Row(
          children: [
            Text(
              formatBytes(content.sizeBytes),
              style: typography.meta.copyWith(color: palette.fg2),
            ),
            SizedBox(width: spacing.sm),
            _DimensionsLabel(bytes: bytes),
          ],
        ),
      ],
    );
  }
}

/// 'W × H px', resolved by decoding the image header asynchronously.
/// Renders nothing until (or unless) the decode succeeds.
class _DimensionsLabel extends StatefulWidget {
  const _DimensionsLabel({required this.bytes});
  final Uint8List bytes;

  @override
  State<_DimensionsLabel> createState() => _DimensionsLabelState();
}

class _DimensionsLabelState extends State<_DimensionsLabel> {
  late Future<({int width, int height})> _size = _decode();

  @override
  void didUpdateWidget(_DimensionsLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) _size = _decode();
  }

  Future<({int width, int height})> _decode() {
    final completer = Completer<({int width, int height})>();
    ui.decodeImageFromList(widget.bytes, (image) {
      completer.complete((width: image.width, height: image.height));
      image.dispose();
    });
    return completer.future;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    return FutureBuilder(
      future: _size,
      builder: (context, snapshot) {
        final size = snapshot.data;
        if (size == null) return const SizedBox.shrink();
        return Text(
          '${size.width} × ${size.height} px',
          style: typography.meta.copyWith(color: palette.fg2),
        );
      },
    );
  }
}

class _CheckerboardPainter extends CustomPainter {
  const _CheckerboardPainter({required this.light, required this.dark});
  final Color light;
  final Color dark;

  static const double _square = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final lightPaint = Paint()..color = light;
    final darkPaint = Paint()..color = dark;
    canvas.drawRect(Offset.zero & size, lightPaint);
    for (var y = 0; y * _square < size.height; y++) {
      for (var x = y.isEven ? 1 : 0; x * _square < size.width; x += 2) {
        canvas.drawRect(
          Rect.fromLTWH(x * _square, y * _square, _square, _square),
          darkPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerboardPainter oldDelegate) =>
      light != oldDelegate.light || dark != oldDelegate.dark;
}
