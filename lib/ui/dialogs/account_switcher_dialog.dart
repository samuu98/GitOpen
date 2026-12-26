import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Shown when a git op fails because the currently-used credential does
/// not have access to the repository (e.g. "repository not found" — typical
/// GitHub response when two accounts share the same host).
///
/// Lists every saved [AuthProfile] for the host, lets the user pick one
/// (binding it to the current repo), or sign in with a fresh account that
/// gets added on the spot.
class AccountSwitcherDialog extends ConsumerStatefulWidget {
  const AccountSwitcherDialog({
    required this.host,
    required this.contextMessage,
    super.key,
    this.currentProfileId,
  });
  final String host;
  final String? currentProfileId;
  final String contextMessage;

  /// Returns the chosen [AuthProfile] (already persisted), or `null` if
  /// the user dismissed without choosing.  Caller is responsible for
  /// binding the repo to the returned profile.
  static Future<AuthProfile?> show(
    BuildContext context, {
    required String host,
    required String contextMessage,
    String? currentProfileId,
  }) {
    return showDialog<AuthProfile>(
      context: context,
      builder: (_) => AccountSwitcherDialog(
        host: host,
        currentProfileId: currentProfileId,
        contextMessage: contextMessage,
      ),
    );
  }

  @override
  ConsumerState<AccountSwitcherDialog> createState() =>
      _AccountSwitcherDialogState();
}

class _AccountSwitcherDialogState extends ConsumerState<AccountSwitcherDialog> {
  late Future<List<AuthProfile>> _profiles;

  @override
  void initState() {
    super.initState();
    _profiles = ref.read(authProfileStoreProvider).forHost(widget.host);
  }

  Future<void> _refresh() async {
    setState(() {
      _profiles = ref.read(authProfileStoreProvider).forHost(widget.host);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return AppDialog(
      title: 'Choose account for ${widget.host}',
      subtitle: widget.contextMessage,
      contentPadding: EdgeInsets.zero,
      content: FutureBuilder<List<AuthProfile>>(
        future: _profiles,
        builder: (_, snap) {
          if (snap.hasError) {
            return AppErrorState(
              message: 'Could not read the saved accounts',
              detail: '${snap.error}',
              onRetry: _refresh,
            );
          }
          if (!snap.hasData) {
            return Padding(
              padding: EdgeInsets.all(spacing.xl),
              child: const AppLoadingState.detail(),
            );
          }
          final profiles = snap.data!;
          if (profiles.isEmpty) {
            return Padding(
              padding: EdgeInsets.all(spacing.lg),
              child: Text(
                'No saved accounts for this host yet.',
                style: typography.body.copyWith(color: p.fg2),
              ),
            );
          }
          return Padding(
            padding: EdgeInsets.all(spacing.sm),
            child: Column(
              children: [
                for (final profile in profiles)
                  AppInteractiveSurface(
                    onTap: () => Navigator.pop(context, profile),
                    selected: profile.id == widget.currentProfileId,
                    semanticLabel:
                        '${profile.username}, ${_kindLabel(profile)}',
                    padding: spacing.compactRow,
                    child: (context, visual) => Row(
                      children: [
                        Icon(
                          Icons.account_circle_outlined,
                          size: spacing.detailIndicatorSize,
                          color: visual.foreground,
                        ),
                        SizedBox(width: spacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                profile.username,
                                style: typography.body.copyWith(color: p.fg0),
                              ),
                              Text(
                                _kindLabel(profile),
                                style: typography.meta.copyWith(color: p.fg2),
                              ),
                            ],
                          ),
                        ),
                        if (profile.id == widget.currentProfileId)
                          Icon(
                            Icons.check,
                            size: spacing.regularIconSize,
                            color: p.accentCurrent,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
      actions: [
        AppButton.secondary(
          label: 'Add account…',
          icon: Icons.person_add_alt_1,
          onPressed: _addAccount,
        ),
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }

  Future<void> _addAccount() async {
    final added = await AuthDialog.show(context, widget.host);
    if (added == null) {
      await _refresh();
      return;
    }
    if (mounted) Navigator.pop(context, added);
  }

  String _kindLabel(AuthProfile p) {
    return switch (p.spec) {
      AuthHttpsPat() => 'HTTPS PAT',
      AuthHttpsBasic() => 'HTTPS Basic',
      AuthSsh() => 'SSH Key',
      AuthGitHubOauth() => 'GitHub OAuth',
      AuthSystemDefault() => 'System default',
    };
  }
}
