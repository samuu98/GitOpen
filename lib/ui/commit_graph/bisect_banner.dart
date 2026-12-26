import 'package:flutter/material.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/bisect_state.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

enum BisectAction { good, bad, skip, reset }

/// Persistent controls for the current bisect candidate or its result.
class BisectBanner extends StatefulWidget {
  const BisectBanner({
    required this.state,
    required this.onAction,
    required this.onSelect,
    super.key,
  });

  final BisectState state;
  final Future<String?> Function(BisectAction action) onAction;
  final void Function(CommitSha sha) onSelect;

  @override
  State<BisectBanner> createState() => _BisectBannerState();
}

class _BisectBannerState extends State<BisectBanner> {
  bool _busy = false;
  String? _error;

  Future<void> _run(BisectAction action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onAction(action);
    } on Object catch (e) {
      error = errorSentence(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final state = widget.state;
    final found = state.firstBad;
    return Container(
      width: double.infinity,
      color: palette.warnBg,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                found == null
                    ? 'Bisect candidate ${state.candidate.short()} — '
                          '${state.subject} · ${state.stepsLeft} '
                          '${state.stepsLeft == 1 ? 'step' : 'steps'} left'
                    : 'First bad commit ${found.short()} — ${state.subject}',
                style: TextStyle(color: palette.fg0, fontSize: 12.5),
              ),
              if (_busy)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              if (found == null) ...[
                AppButton.secondary(
                  compact: true,
                  label: 'Good',
                  onPressed: _busy ? null : () => _run(BisectAction.good),
                ),
                AppButton.secondary(
                  compact: true,
                  label: 'Bad',
                  onPressed: _busy ? null : () => _run(BisectAction.bad),
                ),
                AppButton.secondary(
                  compact: true,
                  label: 'Skip',
                  onPressed: _busy ? null : () => _run(BisectAction.skip),
                ),
              ] else
                AppButton.secondary(
                  compact: true,
                  label: 'Select in graph',
                  onPressed: _busy ? null : () => widget.onSelect(found),
                ),
              AppButton.secondary(
                compact: true,
                label: 'Reset',
                onPressed: _busy ? null : () => _run(BisectAction.reset),
              ),
            ],
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: palette.accentErr, fontSize: 12),
            ),
        ],
      ),
    );
  }
}
