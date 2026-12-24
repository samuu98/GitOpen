import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gitopen/application/github/comment_markdown.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/review_thread_lines.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/bottom_panel/diff_syntax.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/diff_horizontal_scroll.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> openOnTheWeb(Uri address) =>
    launchUrl(address, mode: LaunchMode.externalApplication);

/// The text of a comment of [thread]. Nothing in it loads or opens by itself.
class CommentBody extends StatefulWidget {
  const CommentBody({required this.body, required this.thread, super.key});

  final String body;
  final ReviewThread thread;

  @override
  State<CommentBody> createState() => _CommentBodyState();
}

class _CommentBodyState extends State<CommentBody> {
  late List<CommentBlock> _blocks = parseComment(widget.body);

  @override
  void didUpdateWidget(CommentBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.body != widget.body) _blocks = parseComment(widget.body);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    if (_blocks.isEmpty) {
      return Text(
        'No text',
        style: AppTypography.of(context).body.copyWith(color: palette.fg2),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, block) in _blocks.indexed) ...[
          if (i > 0)
            SizedBox(
              height: switch ((_blocks[i - 1], block)) {
                (CommentText(marker: _?), CommentText(marker: _?)) =>
                  spacing.xxs / 2,
                _ => spacing.sm,
              },
            ),
          switch (block) {
            CommentText() => _text(context, block),
            CommentCode() => _code(context, block),
            CommentSuggestion(:final code) => SuggestedChange(
              lines: suggestedChange(widget.thread, code),
              language: languageForPath(widget.thread.path),
            ),
          },
        ],
      ],
    );
  }

  Widget _text(BuildContext context, CommentText block) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final style = (block.isHeading ? typography.bodyStrong : typography.body)
        .copyWith(
          color: block.isQuote ? palette.fg2 : palette.fg0,
          height: 1.4,
        );
    final text = Text.rich(
      TextSpan(
        style: style,
        children: [for (final span in block.spans) _span(context, span, style)],
      ),
    );
    if (block.isQuote) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.format_quote,
            size: spacing.regularIconSize,
            color: palette.fg3,
            semanticLabel: 'Quote',
          ),
          SizedBox(width: spacing.xs),
          Expanded(child: text),
        ],
      );
    }
    final marker = block.marker;
    if (marker == null) return text;
    return Padding(
      padding: EdgeInsets.only(left: block.indent * spacing.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(marker, style: style),
          SizedBox(width: spacing.xs),
          Expanded(child: text),
        ],
      ),
    );
  }

  InlineSpan _span(BuildContext context, CommentSpan span, TextStyle around) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    var style = span.isCode
        ? typography.mono.copyWith(backgroundColor: palette.bg3)
        : const TextStyle();
    if (span.isBold) {
      style = style.copyWith(
        fontWeight: typography.bodyStrong.fontWeight,
        fontVariations: typography.bodyStrong.fontVariations,
      );
    }
    if (span.isItalic) style = style.copyWith(fontStyle: FontStyle.italic);
    if (span.isStruck) {
      style = style.copyWith(decoration: TextDecoration.lineThrough);
    }
    final link = span.link;
    if (link == null) return TextSpan(text: span.text, style: style);
    // A widget, so the Tab key gets to it.
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: MediaQuery.withNoTextScaling(
        child: _Link(
          address: link,
          child: Text(
            span.text,
            style: around
                .merge(style)
                .copyWith(
                  color: palette.accentRemote,
                  decoration: TextDecoration.underline,
                  decorationColor: palette.accentRemote,
                ),
          ),
        ),
      ),
    );
  }

  Widget _code(BuildContext context, CommentCode block) {
    final palette = AppPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.bg1,
        border: Border.all(color: palette.border),
        borderRadius: AppRadii.of(context).controlRadius,
      ),
      child: DiffHorizontalScroll(
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.of(context).sm),
          child: Text.rich(
            TextSpan(
              children: buildHighlightedSpans(
                block.code,
                switch (block.language) {
                  final language? => languageForPath('code.$language'),
                  null => null,
                },
                baseColor: palette.fg0,
                colors: palette.syntax,
              ),
            ),
            style: AppTypography.of(context).mono,
            softWrap: false,
          ),
        ),
      ),
    );
  }
}

class _Link extends StatelessWidget {
  const _Link({required this.address, required this.child});

  final Uri address;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    link: true,
    child: AppInteractiveSurface(
      onTap: () => unawaited(openOnTheWeb(address)),
      tooltip: '$address',
      alignment: null,
      borderRadius: AppRadii.of(context).signRadius,
      child: (context, visual) => child,
    ),
  );
}

/// A proposed change, or the lines a comment was written on, as a small diff.
class SuggestedChange extends StatelessWidget {
  const SuggestedChange({
    required this.lines,
    required this.language,
    super.key,
    this.title = 'Suggested change',
  });

  final List<DiffLine> lines;
  final String? language;
  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Semantics(
      container: true,
      label: title,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.bg1,
          border: Border.all(color: palette.border),
          borderRadius: AppRadii.of(context).controlRadius,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                spacing.sm,
                spacing.xxs + 1,
                spacing.sm,
                spacing.xxs,
              ),
              child: ExcludeSemantics(
                child: Text(
                  title,
                  style: AppTypography.of(
                    context,
                  ).meta.copyWith(color: palette.fg2),
                ),
              ),
            ),
            if (lines.isEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  spacing.sm,
                  0,
                  spacing.sm,
                  spacing.xs,
                ),
                child: Text(
                  'Takes these lines away.',
                  style: AppTypography.of(
                    context,
                  ).body.copyWith(color: palette.fg0),
                ),
              )
            else
              HunkLines(
                lines: lines,
                language: language,
                rows: DiffRows(lines, split: false, wordDiff: true),
              ),
            SizedBox(height: spacing.xxs),
          ],
        ),
      ),
    );
  }
}
