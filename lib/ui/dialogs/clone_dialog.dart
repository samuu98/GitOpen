import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_check_row.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/app_select.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/welcome/workspace_ready.dart';
import 'package:path/path.dart' as p;

class CloneDialog extends ConsumerStatefulWidget {
  const CloneDialog({super.key});
  static Future<void> show(BuildContext context) =>
      showDialog(context: context, builder: (_) => const CloneDialog());

  @override
  ConsumerState<CloneDialog> createState() => _State();
}

class _State extends ConsumerState<CloneDialog> {
  static const _opening = ButtonWork(name: 'Opening');

  final _urlCtl = TextEditingController();
  final _parentCtl = TextEditingController();
  final _nameCtl = TextEditingController();
  final _urlFocus = FocusNode();
  final _parentFocus = FocusNode();
  final _nameFocus = FocusNode();

  /// The field that was empty when Clone was pressed.
  TextEditingController? _missing;

  /// The name was typed: the address no longer gives it.
  bool _named = false;
  bool _openAfter = true;
  bool _busy = false;
  List<AuthProfile> _accounts = const [];
  AuthProfile? _account;
  Future<void>? _loadingAccounts;
  ({String? host, bool ssh, String? user})? _address;
  int _lookup = 0;

  /// Where the clone is, for its button. Null at rest.
  ButtonWork? _work;

  /// Says "Done" on the button until this closes the dialog.
  Timer? _done;
  bool _cancelled = false;
  String? _operationId;
  StreamSubscription<GitProgress>? _subscription;
  String? _error;
  String? _loadError;
  RepoLocation? _readyRepo;

  /// Where the clone is, once git is done: what is left is to open it.
  String? _cloned;

  @override
  void dispose() {
    final sub = _subscription;
    if (sub != null) unawaited(sub.cancel());
    _done?.cancel();
    _urlCtl.dispose();
    _parentCtl.dispose();
    _nameCtl.dispose();
    _urlFocus.dispose();
    _parentFocus.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  /// The folder the clone makes, or null until its two parts are there.
  String? get _dest {
    final parent = _parentCtl.text.trim();
    final name = _nameCtl.text.trim();
    return parent.isEmpty || name.isEmpty
        ? null
        : p.normalize(p.join(parent, name));
  }

  bool _isMissing(TextEditingController field) =>
      _missing == field && field.text.trim().isEmpty;

  /// Leads to the first empty field, if any.
  bool _askForMissing() {
    for (final (field, focus) in [
      (_urlCtl, _urlFocus),
      (_parentCtl, _parentFocus),
      (_nameCtl, _nameFocus),
    ]) {
      if (field.text.trim().isNotEmpty) continue;
      setState(() => _missing = field);
      focus.requestFocus();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final dest = _dest;
    // Once it runs, what is in the folder is the clone.
    final taken =
        dest != null &&
        !_busy &&
        _cloned == null &&
        (ref.watch(folderTakenProvider(dest)).value ?? false);
    final isSettled = _busy || _cloned != null;
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final body = AppTypography.of(context).body;
    return PopScope(
      canPop: !_busy,
      child: AppDialog(
        title: 'Clone repository',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _urlCtl,
              focusNode: _urlFocus,
              readOnly: isSettled,
              autofocus: true,
              style: body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'Repository URL',
                hint: 'https://github.com/user/repo.git',
              ),
              onChanged: (url) => setState(() {
                if (!_named) _nameCtl.text = repositoryNameOf(url);
                final address = (
                  host: remoteHost(url),
                  ssh: isSsh(url),
                  user: Uri.tryParse(url.trim())?.userInfo.split(':').first,
                );
                if (_address != address) {
                  _address = address;
                  _accounts = const [];
                  _account = null;
                  _loadingAccounts = _loadAccounts(url.trim());
                }
              }),
            ),
            if (_isMissing(_urlCtl))
              const AppDialogError('Enter the address of the repository.'),
            if (_accounts.length > 1) ...[
              SizedBox(height: spacing.md),
              Text('Account', style: body.copyWith(color: palette.fg2)),
              SizedBox(height: spacing.xs),
              IgnorePointer(
                ignoring: isSettled,
                child: AppSelect<String>(
                  label: 'Account',
                  value: _account?.id ?? '',
                  options: {
                    for (final account in _accounts)
                      account.id: '${account.username} on ${account.host}',
                    '': 'None',
                  },
                  onChanged: (id) {
                    if (_busy || _cloned != null) return;
                    setState(() {
                      _account = _accounts.where((p) => p.id == id).firstOrNull;
                    });
                  },
                ),
              ),
            ],
            SizedBox(height: spacing.md),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _parentCtl,
                    focusNode: _parentFocus,
                    readOnly: isSettled,
                    style: body.copyWith(color: palette.fg0),
                    decoration: appInputDecoration(
                      context,
                      label: 'Folder to put it in',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                SizedBox(width: spacing.xs),
                AppIconButton(
                  icon: Icons.folder_open,
                  tooltip: 'Browse…',
                  onPressed: isSettled ? null : _pickParent,
                ),
              ],
            ),
            if (_isMissing(_parentCtl))
              const AppDialogError('Choose the folder to put it in.'),
            SizedBox(height: spacing.md),
            TextField(
              controller: _nameCtl,
              focusNode: _nameFocus,
              readOnly: isSettled,
              style: body.copyWith(color: palette.fg0),
              decoration: appInputDecoration(
                context,
                label: 'Name of the new folder',
              ),
              onChanged: (name) =>
                  setState(() => _named = name.trim().isNotEmpty),
            ),
            if (_isMissing(_nameCtl))
              const AppDialogError('Enter the name of the new folder.'),
            if (dest != null) ...[
              SizedBox(height: spacing.sm),
              Text(
                'It will be in $dest',
                style: body.copyWith(color: palette.fg2),
              ),
            ],
            if (taken)
              const AppDialogError(
                'That folder is already there and is not empty. Choose another '
                'name or another folder.',
              ),
            SizedBox(height: spacing.xs),
            AppCheckRow(
              label: 'Open after clone',
              value: _openAfter,
              onChanged: _cloned != null
                  ? null
                  : (v) => setState(() => _openAfter = v),
            ),
            if (_error case final error?) AppDialogError(error),
            if (_loadError != null) ...[
              SizedBox(height: spacing.md),
              AppErrorState(
                message: 'Could not load repository',
                detail: _loadError,
                onRetry: _retryReady,
              ),
            ],
          ],
        ),
        actions: [
          AppButton.secondary(
            label: _done == null ? 'Cancel' : 'Close',
            onPressed: _cancel,
          ),
          ProgressButton(
            work: _work,
            succeeded: _done != null,
            child: AppButton.primary(
              icon: Icons.download,
              label: _error == null ? 'Clone' : 'Retry',
              onPressed: _busy || _loadError != null
                  ? null
                  : _cloned == null
                  ? _clone
                  : _retryOpen,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _cancel() async {
    if (!_busy) {
      Navigator.pop(context);
      return;
    }
    if (_cancelled) return;
    _cancelled = true;
    final id = _operationId;
    if (id == null) {
      _close();
    } else {
      ref.read(operationsProvider.notifier).cancel(id);
    }
  }

  void _close() {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _work = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  /// Leaves "Done" on the button long enough to be read.
  void _finish() {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _work = null;
      _done = Timer(ProgressButton.doneFor, () {
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
          Navigator.pop(context);
        }
      });
    });
  }

  Future<void> _pickParent() async {
    final dir = await ref
        .read(folderPickerProvider)
        .pickFolder('Folder to put it in');
    if (dir == null || !mounted || _busy || _cloned != null) return;
    setState(() => _parentCtl.text = dir);
  }

  Future<void> _clone() async {
    if (_busy || _done != null || _askForMissing()) return;
    final url = _urlCtl.text.trim();
    final dest = _dest!;
    setState(() {
      _busy = true;
      _work = const ButtonWork(name: 'Cloning');
      _cancelled = false;
      _error = null;
      _loadError = null;
      _readyRepo = null;
    });
    // Asked again: the folder may have changed since it was typed.
    final taken = await ref.refresh(folderTakenProvider(dest).future);
    if (!mounted || _cancelled) return;
    if (taken) {
      setState(() {
        _busy = false;
        _work = null;
      });
      return;
    }
    final ops = ref.read(operationsProvider.notifier);
    final done = Completer<void>();
    final id = ops.start(
      OpKind.clone,
      'Cloning $url',
      onCancel: () {
        _cancelled = true;
        final sub = _subscription;
        if (sub == null) {
          if (!done.isCompleted) done.complete();
        } else {
          unawaited(sub.cancel());
          if (!done.isCompleted) done.complete();
        }
      },
    );
    _operationId = id;
    final write = ref.read(gitWriteOperationsProvider);
    final errorText = ref.read(gitErrorTextProvider);
    try {
      await _loadingAccounts;
      if (!_cancelled) {
        _subscription = write
            .clone(
              _chosen == null ? url : splitUrlCredential(url).url,
              dest,
              auth: _account?.spec,
            )
            .listen(
              (ev) {
                ops.updateProgress(id, ev.fraction, ev.phase);
                if (!mounted) return;
                setState(
                  () => _work = ButtonWork(
                    name: 'Cloning',
                    phase: ev.phase,
                    fraction: ev.fraction,
                  ),
                );
              },
              onError: (Object e, StackTrace s) {
                if (!done.isCompleted) done.completeError(e, s);
              },
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
              cancelOnError: true,
            );
      }
      await done.future;
      if (_cancelled) {
        _close();
        return;
      }
      _cloned = dest;
      if ((_openAfter || _chosen != null) && mounted && !await _open(dest)) {
        if (_cancelled) _close();
        return;
      }
      ops.finishSuccess(id);
      _finish();
    } on Object catch (e) {
      final message = errorText(e);
      // Said here, not in a toast behind it as well.
      if (!_cancelled) ops.finishFailure(id, message, quiet: mounted);
      // Inline error + retry: the dialog stays open with the inputs intact
      // so the user can fix the URL/destination and try again.
      _failed(message);
    } finally {
      await _subscription?.cancel();
      _subscription = null;
      _operationId = null;
    }
  }

  /// Only a choice between accounts is bound to the repository.
  AuthProfile? get _chosen => _accounts.length > 1 ? _account : null;

  /// Registers the clone in [folder]. False when it was cancelled or the dialog
  /// went meanwhile.
  Future<bool> _open(String folder) async {
    final manager = ref.read(workspaceManagerProvider.notifier);
    final active = ref.read(activeWorkspaceIdProvider.notifier);
    final organizer = ref.read(repoOrganizerProvider.notifier);
    setState(() => _work = _opening);
    final ws = await manager.open(folder);
    if (!mounted || _cancelled) return false;
    if (_chosen case final chosen?) {
      final settings = ref.read(appSettingsProvider.notifier);
      await settings.loaded;
      if (!mounted || _cancelled) return false;
      await settings.setAuthBinding(
        accountBindingKey(ws.location.id.value, chosen.spec),
        chosen.id,
      );
    }
    await organizer.refresh();
    if (!mounted || _cancelled) return false;
    if (!_openAfter) return true;
    _readyRepo = ws.location;
    await ref.read(workspaceReadyProvider(ws.location).future);
    if (!mounted || _cancelled) return false;
    active.state = ws.location.id;
    return true;
  }

  void _failed(String message) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _work = null;
      if (_readyRepo != null) {
        _loadError = message;
      } else {
        _error = message;
      }
    });
  }

  Future<void> _retryOpen() async {
    if (_busy || _done != null) return;
    final errorText = ref.read(gitErrorTextProvider);
    setState(() {
      _busy = true;
      _cancelled = false;
      _error = null;
    });
    try {
      if (await _open(_cloned!)) _finish();
    } on Object catch (error) {
      _failed(errorText(error));
    }
  }

  Future<void> _loadAccounts(String url) async {
    final lookup = ++_lookup;
    final accounts = await _savedAccounts(url);
    if (!mounted || lookup != _lookup) return;
    final user = _address?.user;
    setState(() {
      _accounts = accounts;
      _account = accounts
              .where(
                (p) => p.username == user ||
                    Uri.encodeComponent(p.username) == user,
              )
              .firstOrNull ??
          accounts.firstOrNull;
    });
  }

  /// Unreadable saved accounts must not stop a clone that may not need one.
  Future<List<AuthProfile>> _savedAccounts(String url) async {
    final host = remoteHost(url);
    if (host == null) return const [];
    try {
      final saved = await ref.read(authProfileStoreProvider).forHost(host);
      return accountsForUrl(url, saved);
    } on Object catch (error) {
      if (mounted) {
        ref.read(loggerProvider).w('clone: saved accounts unavailable: $error');
      }
      return const [];
    }
  }

  Future<void> _retryReady() async {
    final repo = _readyRepo;
    if (_busy || repo == null) return;
    setState(() {
      _busy = true;
      _work = _opening;
      _loadError = null;
    });
    try {
      await retryWorkspaceReady(
        ProviderScope.containerOf(context, listen: false),
        repo,
      );
      if (!mounted) return;
      ref.read(activeWorkspaceIdProvider.notifier).state = repo.id;
      _finish();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _work = null;
          _loadError = ref.read(gitErrorTextProvider)(error);
        });
      }
    }
  }
}
