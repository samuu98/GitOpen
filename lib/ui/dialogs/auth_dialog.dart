import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/account_emails.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/github_oauth_tab.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Dialog that lets the user sign in with one of three methods:
///  - HTTPS personal-access-token (username + token)
///  - SSH key (path to private key)
///  - GitHub OAuth Device Flow (for `github.com`)
///
/// On success the credential is persisted as an [AuthProfile] in the
/// [authProfileStoreProvider] and returned to the caller, so the caller
/// can bind the current repository to that profile if desired.
class AuthDialog extends ConsumerStatefulWidget {
  const AuthDialog({
    required this.host,
    super.key,
    this.editing,
    this.again = false,
    this.githubLogin = false,
  });
  final String host;

  /// When non-null, the dialog edits the existing profile (same id, host)
  /// instead of creating a new one.
  final AuthProfile? editing;

  /// Signs in again as [editing]. Someone else, or somebody the host does not
  /// name, gets a new profile: other repositories use that one.
  final bool again;
  final bool githubLogin;

  static Future<AuthProfile?> show(
    BuildContext context,
    String host, {
    AuthProfile? editing,
    bool again = false,
    bool githubLogin = false,
  }) {
    return showDialog<AuthProfile>(
      context: context,
      builder: (_) => AuthDialog(
        host: host,
        editing: editing,
        again: again,
        githubLogin: githubLogin,
      ),
    );
  }

  @override
  ConsumerState<AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends ConsumerState<AuthDialog>
    with SingleTickerProviderStateMixin {
  /// The tallest of the tabs, so the dialog does not change size with them:
  /// the sign-in of GitHub, or two fields.
  static const double _signInHeight = 240;
  static const double _fieldsHeight = 160;

  late final bool _isGitHub = sameHost(widget.host, 'github.com');
  late final TabController _tabs;
  final _userCtl = TextEditingController();
  final _tokenCtl = TextEditingController();
  final _sshPathCtl = TextEditingController();
  final _sshLabelCtl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: _isGitHub ? 3 : 2,
      initialIndex: _isGitHub && widget.githubLogin ? 2 : 0,
      vsync: this,
    )..addListener(() => setState(() {}));
    final existing = widget.editing;
    if (existing != null) {
      _userCtl.text = existing.username;
      _sshLabelCtl.text = existing.username;
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _userCtl.dispose();
    _tokenCtl.dispose();
    _sshPathCtl.dispose();
    _sshLabelCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return AppDialog(
      title: widget.editing != null
          ? 'Edit credential for ${widget.host}'
          : 'Add credential for ${widget.host}',
      contentPadding: EdgeInsets.zero,
      busy: _busy,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: double.infinity,
            child: ListenableBuilder(
              listenable: _tabs,
              builder: (context, _) => SegmentedChoice<int>.tabs(
                label: 'Kind of credential',
                options: {
                  0: 'HTTPS Token',
                  1: 'SSH Key',
                  if (_isGitHub) 2: 'GitHub Login',
                },
                value: _tabs.index,
                onChanged: _tabs.animateTo,
              ),
            ),
          ),
          Divider(height: 1, thickness: 1, color: palette.border),
          SizedBox(
            height: _isGitHub ? _signInHeight : _fieldsHeight,
            child: TabBarView(
              controller: _tabs,
              children: [
                _httpsTab(context),
                _sshTab(context),
                if (_isGitHub)
                  GitHubOAuthTab(
                    clientId:
                        ref.read(appSettingsProvider).githubClientId ?? '',
                    onToken: _onGitHubToken,
                  ),
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: EdgeInsets.all(spacing.lg),
              child: AppDialogError(_error!),
            ),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        // The sign-in of GitHub saves by itself.
        if (_tabs.index != 2)
          AppButton.primary(
            label: 'Save',
            onPressed: _busy ? null : _onSubmit,
          ),
      ],
    );
  }

  Widget _httpsTab(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: EdgeInsets.all(spacing.lg),
      child: Column(
        children: [
          TextField(
            controller: _userCtl,
            style: typography.body.copyWith(color: palette.fg0),
            decoration: appInputDecoration(context, label: 'Username'),
          ),
          SizedBox(height: spacing.md),
          TextField(
            controller: _tokenCtl,
            obscureText: true,
            style: typography.body.copyWith(color: palette.fg0),
            decoration: appInputDecoration(
              context,
              label: 'Personal Access Token',
            ),
          ),
        ],
      ),
    );
  }

  Widget _sshTab(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return Padding(
      padding: EdgeInsets.all(spacing.lg),
      child: Column(
        children: [
          TextField(
            controller: _sshLabelCtl,
            style: typography.body.copyWith(color: palette.fg0),
            decoration: appInputDecoration(
              context,
              label: 'Account label (e.g. github username)',
            ),
          ),
          SizedBox(height: spacing.md),
          TextField(
            controller: _sshPathCtl,
            style: typography.body.copyWith(color: palette.fg0),
            decoration: appInputDecoration(
              context,
              label: 'Path to private key',
              hint: '~/.ssh/id_ed25519',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _onGitHubToken(String token) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Resolve the actual GitHub username so the profile shows up labeled
      // correctly in the account switcher.  Without this two GitHub
      // accounts would both surface as the generic "(unknown)".
      // The sentinel is for a failure, which must not block the sign-in.
      final login = await ref.read(gitHubUserServiceProvider).fetchLogin(token);
      final profile = await _saveProfile(
        username: login ?? '(github user)',
        spec: AuthGitHubOauth(token),
        login: login,
      );
      if (mounted) Navigator.pop(context, profile);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error =
              'Sign-in succeeded but could not save profile: '
              '${errorSentence(e)}';
        });
      }
    }
  }

  Future<void> _onSubmit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      AuthSpec spec;
      String username;
      if (_tabs.index == 0) {
        // A pasted token often brings a line break along.
        final token = _tokenCtl.text.trim();
        if (_userCtl.text.trim().isEmpty || token.isEmpty) {
          throw const FormatException(
            'Username and token are required.',
          );
        }
        username = _userCtl.text.trim();
        spec = AuthHttpsPat(username: username, token: token);
      } else {
        if (_sshPathCtl.text.trim().isEmpty) {
          throw const FormatException('Key path is required.');
        }
        username = _sshLabelCtl.text.trim().isEmpty
            ? '(ssh)'
            : _sshLabelCtl.text.trim();
        spec = AuthSsh(privateKeyPath: _sshPathCtl.text.trim());
      }
      final token = widget.again ? githubApiToken(spec) : null;
      final profile = await _saveProfile(
        username: username,
        spec: spec,
        login: token == null
            ? null
            : await ref.read(gitHubUserServiceProvider).fetchLogin(token),
      );
      if (mounted) Navigator.pop(context, profile);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is FormatException
              ? e.message
              : 'Save failed: ${errorSentence(e)}';
        });
      }
    }
  }

  /// The [login] is who the host says the credential is of, when it does.
  Future<AuthProfile> _saveProfile({
    required String username,
    required AuthSpec spec,
    String? login,
  }) async {
    final store = ref.read(authProfileStoreProvider);
    final emails = await populatedEmails(
      host: widget.host,
      spec: spec,
      fetch: (token) async =>
          (await ref.read(gitHubUserServiceProvider).fetchAccount(token))
              .emails,
    );
    final editing = widget.editing;
    final other =
        widget.again &&
        editing != null &&
        !_isOf(editing, login: login, emails: emails);
    return store.upsert(
      id: other ? null : editing?.id,
      host: widget.host,
      username: other ? login ?? username : username,
      spec: spec,
      emails: {if (!other) ...?editing?.emails, ...emails},
    );
  }

  /// Whether [profile] is known to be the account of [login]. One saved without
  /// its name is told by the emails.
  static bool _isOf(
    AuthProfile profile, {
    required String? login,
    required Set<String> emails,
  }) => profile.isNamed
      ? profile.username.toLowerCase() == login?.toLowerCase()
      : login != null &&
            emails.any((email) => profile.emails.contains(email.toLowerCase()));
}
