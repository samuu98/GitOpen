import 'package:flutter/material.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Filterable single-select branch list used by the toolbar's switch/delete
/// flows. Pops with the selected branch name, or null on cancel.
class BranchPickerDialog extends StatefulWidget {
  const BranchPickerDialog({
    required this.title,
    required this.branches,
    this.message,
    this.initial,
    this.currentUpstream,
    this.confirmLabel = 'OK',
    super.key,
  });
  factory BranchPickerDialog.remote({
    required List<Remote> remotes,
    required String branch,
    required String title,
    required String confirmLabel,
    String? upstream,
    Key? key,
  }) {
    final matches = <String>[];
    final others = <String>[];
    String? current;
    for (final remote in remotes) {
      for (final b in remote.branches) {
        if (b.fullName == upstream) current = b.name;
        if (b.name == '${remote.name}/$branch') {
          matches.add(b.name);
        } else {
          others.add(b.name);
        }
      }
    }
    final choices = [...matches, ...others];
    return BranchPickerDialog(
      key: key,
      title: title,
      branches: choices,
      initial: matches.firstOrNull,
      currentUpstream: current,
      confirmLabel: confirmLabel,
      message: choices.isNotEmpty
          ? null
          : remotes.isEmpty
          ? 'Add a remote, then push this branch.'
          : 'Push this branch first, or fetch the remote branches.',
    );
  }

  final String title;
  final List<String> branches;
  final String? message;
  final String? initial;
  final String? currentUpstream;
  final String confirmLabel;

  @override
  State<BranchPickerDialog> createState() => _BranchPickerDialogState();
}

class _BranchPickerDialogState extends State<BranchPickerDialog> {
  late String? _selected = widget.initial;
  String _filter = '';

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final filtered = widget.branches
        .where((b) => b.toLowerCase().contains(_filter.toLowerCase()))
        .toList();
    return AppDialog(
      title: widget.title,
      width: 380,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              autofocus: true,
              style: TextStyle(color: palette.fg0, fontSize: 13),
              decoration: appInputDecoration(context, label: 'Filter…')
                  .copyWith(
                    prefixIcon: Icon(
                      Icons.search,
                      size: 16,
                      color: palette.fg2,
                    ),
                  ),
              onChanged: (v) => setState(() => _filter = v),
              onSubmitted: (_) {
                final chosen = filtered.contains(_selected)
                    ? _selected
                    : filtered.firstOrNull;
                if (chosen != null) Navigator.pop(context, chosen);
              },
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.message == null ? filtered.length : 1,
                itemBuilder: (_, i) {
                  if (widget.message case final message?) {
                    return Text(message, style: TextStyle(color: palette.fg2));
                  }
                  final b = filtered[i];
                  final selected = _selected == b;
                  return InkWell(
                    onTap: () => setState(() => _selected = b),
                    child: Container(
                      color: selected ? palette.bgAccent : Colors.transparent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            b,
                            style: TextStyle(
                              fontSize: 13,
                              color: selected ? palette.fg0 : palette.fg2,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                          if (b == widget.currentUpstream)
                            Text(
                              'Current upstream',
                              style: AppTypography.of(
                                context,
                              ).caption.copyWith(color: palette.fg2),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        AppButton.primary(
          label: widget.confirmLabel,
          onPressed: filtered.contains(_selected)
              ? () => Navigator.pop(context, _selected)
              : null,
        ),
      ],
    );
  }
}
