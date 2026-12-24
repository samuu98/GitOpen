import 'package:flutter/widgets.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';

/// Said by the confirmations of actions a restore point covers.
const restorePointNote =
    'A restore point keeps what is removed for 30 days. It does not cover '
    'ignored files or the contents of submodules.';

/// The first ten of [names], and how many more there are.
String shortList(List<String> names, {String separator = ', '}) => [
  ...names.take(10),
  if (names.length > 10) 'and ${names.length - 10} more',
].join(separator);

/// Asks whether to go on although a restore point cannot hold [files].
Future<bool> confirmUncoveredFiles(
  BuildContext context,
  List<String> files,
) async {
  if (!context.mounted) return false;
  return ConfirmDialog.show(
    context,
    title: 'Continue without saving these files?',
    body:
        'They are too large for a restore point, so if this action removes '
        'them they cannot be brought back:\n'
        '${shortList(files, separator: '\n')}',
    confirmLabel: 'Continue',
    dangerous: true,
  );
}
