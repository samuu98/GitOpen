import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/device_flow_controller.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:url_launcher/url_launcher.dart';

/// The "GitHub Login" tab of the auth dialog: a thin view over the
/// application-layer [DeviceFlowController]. The widget renders the current
/// state, opens the browser when the user code is ready, and reports the
/// access token to the dialog via [onToken]; all sequencing lives in the
/// controller.
class GitHubOAuthTab extends ConsumerStatefulWidget {
  const GitHubOAuthTab({
    required this.clientId,
    required this.onToken,
    super.key,
  });
  final String clientId;
  final Future<void> Function(String token) onToken;

  @override
  ConsumerState<GitHubOAuthTab> createState() => _GitHubOAuthTabState();
}

class _GitHubOAuthTabState extends ConsumerState<GitHubOAuthTab> {
  late final DeviceFlowController _controller;
  StreamSubscription<DeviceFlowState>? _sub;

  @override
  void initState() {
    super.initState();
    _controller = DeviceFlowController(
      ref.read(deviceFlowPortProvider)(widget.clientId),
    );
    _sub = _controller.states.listen(_onState);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    // Drops any in-flight poll result so a token arriving after the dialog
    // closed can't fire callbacks on a dead widget.
    _controller.cancel();
    super.dispose();
  }

  void _onState(DeviceFlowState s) {
    setState(() {});
    switch (s) {
      case DeviceFlowAwaitingAuthorization(:final verificationUri):
        unawaited(_openBrowser(verificationUri));
      case DeviceFlowSucceeded(:final token):
        unawaited(widget.onToken(token));
      case DeviceFlowIdle():
      case DeviceFlowRequestingCode():
      case DeviceFlowFailed():
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.all(spacing.lg),
      child: switch (_controller.state) {
        DeviceFlowIdle() => _buildIdle(),
        DeviceFlowAwaitingAuthorization(:final userCode) => _buildWaiting(
          userCode,
        ),
        // While the code is being requested — and after success, while the
        // dialog saves the profile — show the plain spinner.
        DeviceFlowRequestingCode() || DeviceFlowSucceeded() => _buildPolling(),
        DeviceFlowFailed(:final message) => _buildError(message),
      },
    );
  }

  Widget _buildIdle() {
    return Center(
      child: AppButton.primary(
        icon: Icons.login,
        label: 'Sign in with GitHub',
        onPressed: () => unawaited(_controller.start()),
      ),
    );
  }

  Widget _buildWaiting(String userCode) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          'Enter this code on GitHub:',
          style: typography.meta.copyWith(color: palette.fg2),
        ),
        SizedBox(height: spacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SelectableText(
              userCode,
              style: AppTypography.of(context).mono.copyWith(
                color: palette.fg0,
                fontSize: typography.pageTitle.fontSize,
                fontWeight: FontWeight.w700,
                letterSpacing: spacing.xxs,
              ),
            ),
            SizedBox(width: spacing.sm),
            AppIconButton(
              icon: Icons.copy,
              tooltip: 'Copy code',
              onPressed: () => Clipboard.setData(ClipboardData(text: userCode)),
            ),
          ],
        ),
        SizedBox(height: spacing.sm),
        AppButton.secondary(
          icon: Icons.open_in_browser,
          label: 'Open GitHub',
          onPressed: () {
            if (_controller.state case DeviceFlowAwaitingAuthorization(
              :final verificationUri,
            )) {
              unawaited(_openBrowser(verificationUri));
            }
          },
        ),
        SizedBox(height: spacing.sm),
        const AppLoadingState.detail(),
        SizedBox(height: spacing.xs),
        Text(
          'Waiting for authorisation…',
          style: typography.meta.copyWith(color: palette.fg2),
        ),
      ],
    );
  }

  Widget _buildPolling() {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppLoadingState.detail(),
          SizedBox(height: spacing.md),
          Text(
            'Waiting for GitHub authorisation…',
            style: typography.meta.copyWith(color: palette.fg2),
          ),
        ],
      ),
    );
  }

  Widget _buildError(String message) => AppErrorState(
    message: 'Could not sign in',
    detail: message,
    retryLabel: 'Try again',
    onRetry: _controller.reset,
  );

  Future<void> _openBrowser(String uri) async {
    final url = Uri.parse(uri);
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }
}
