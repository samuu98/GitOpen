import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

enum CheckoutAction { discard, stash, keep }

/// Shown before a checkout when the working tree is dirty. Asks the user
/// what to do with the pending changes: discard, stash, or keep (attempt
/// checkout as-is). When git refuses to keep them, it asks again without that.
class CheckoutChangesDialog extends StatelessWidget {
  const CheckoutChangesDialog({
    required this.targetRef,
    required this.changed,
    this.undiscardable = const [],
    this.inTheWay,
    this.pulling = false,
    super.key,
  });
  final String targetRef;
  final bool pulling;

  /// The files with uncommitted changes.
  final List<String> changed;

  /// Submodules with changes and nested repositories. Discard is not offered
  /// while there are any.
  final List<String> undiscardable;

  /// The files that git refused to keep the changes of, or null before.
  final List<String>? inTheWay;

  static Future<CheckoutAction?> show(
    BuildContext context,
    String targetRef, {
    required List<String> changed,
    List<String> undiscardable = const [],
    List<String>? inTheWay,
    bool pulling = false,
  }) async {
    return showDialog<CheckoutAction>(
      context: context,
      builder: (_) => CheckoutChangesDialog(
        targetRef: targetRef,
        changed: changed,
        undiscardable: undiscardable,
        inTheWay: inTheWay,
        pulling: pulling,
      ),
    );
  }

  String get _question {
    if (pulling) {
      final files = changed.isEmpty
          ? ''
          : '\n${shortList(changed, separator: '\n')}';
      return 'Your changes are in the way of the pull.$files\n\n'
          'Stash puts your tracked changes aside and brings them back after '
          'the pull. If there is a conflict, they stay in Stashes.';
    }
    final refused = inTheWay;
    if (refused == null) {
      return 'You have uncommitted changes in '
          '${changed.length == 1 ? '1 file' : '${changed.length} files'}:\n'
          '${shortList(changed, separator: '\n')}\n\n'
          'What would you like to do with them?';
    }
    final files = refused.isEmpty ? changed : refused;
    return 'These changes cannot be kept: '
        '${files.length == 1 ? 'the file is' : 'the files are'} different on '
        '"$targetRef".\n'
        '${shortList(files, separator: '\n')}\n\n'
        'Nothing has moved. Stash puts all your changes aside, and you can '
        'bring them back later.';
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final canKeep = !pulling && inTheWay == null;
    void stash() => Navigator.pop(context, CheckoutAction.stash);
    return AppDialog(
      title: pulling ? 'Pull with unfinished work?' : 'Switch to "$targetRef"',
      width: AppDialog.wide,
      content: Text(
        '$_question'
        '${undiscardable.isEmpty ? '' : '\n\nThey cannot be discarded, '
                  'because this could not be undone for a submodule or a '
                  'nested repository:\n${undiscardable.join('\n')}'}',
        style: typography.body.copyWith(color: palette.fg0),
      ),
      actions: [
        // Away from the two that lose nothing.
        if (!pulling && undiscardable.isEmpty)
          HoldButton(
            quiet: true,
            label: 'Discard',
            onConfirmed: () => Navigator.pop(context, CheckoutAction.discard),
          ),
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        if (canKeep) ...[
          AppButton.secondary(label: 'Stash', onPressed: stash),
          AppButton.primary(
            label: 'Keep & switch',
            autofocus: true,
            onPressed: () => Navigator.pop(context, CheckoutAction.keep),
          ),
        ] else
          AppButton.primary(
            label: pulling ? 'Stash, pull and bring back' : 'Stash',
            autofocus: true,
            onPressed: stash,
          ),
      ],
    );
  }
}
