import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/git_identity/git_identity.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/settings_store.dart';

const _defaultBindings = <String, List<LogicalKeyboardKey>>{
  'commit': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.enter],
  'commitAndPush': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.enter,
  ],
  'undo': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyZ],
  'redo': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyZ,
  ],
  'fetch': [LogicalKeyboardKey.f5],
  'push': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyP,
  ],
  'pull': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyL,
  ],
  'stash': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyS,
  ],
  'newBranch': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyN,
  ],
  'amend': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyA,
  ],
  'focusMessage': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyM,
  ],
  'refresh': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyR],
  'openRepoSelector': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyT],
  'openSettings': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.comma],
  'commandPalette': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyP],
  'searchCommits': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyF],
  'toggleBranches': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyB],
  'showStashes': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyB,
  ],
  'viewHistory': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.digit1],
  'viewChanges': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.digit2],
  'viewPullRequests': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.digit3,
  ],
  'viewActivity': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.digit4],
  'viewLfs': [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.digit5],
  'viewRepositories': [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.keyT,
  ],
};

/// Whether [keys] can be a shortcut: Ctrl, Alt or Meta with another key, or a
/// function key. Anything else is what people type or move around with.
bool isShortcut(LogicalKeySet keys) {
  final pressed = LogicalKeyboardKey.collapseSynonyms(keys.keys);
  final plain = pressed.difference(_modifiers);
  if (plain.length != 1) return false;
  final id = plain.single.keyId;
  return id >= LogicalKeyboardKey.f1.keyId &&
          id <= LogicalKeyboardKey.f24.keyId ||
      pressed.any((k) => k != LogicalKeyboardKey.shift && !plain.contains(k));
}

final _modifiers = {
  LogicalKeyboardKey.control,
  LogicalKeyboardKey.alt,
  LogicalKeyboardKey.meta,
  LogicalKeyboardKey.shift,
};

class AppSettingsNotifier extends StateNotifier<AppSettingsState> {
  AppSettingsNotifier(this._repo) : super(_defaults()) {
    loaded = _load();
  }
  final SettingsStore _repo;

  /// Completes when the saved settings have replaced the defaults.
  late final Future<void> loaded;

  static AppSettingsState _defaults() {
    final defaults = <String, LogicalKeySet>{};
    for (final entry in _defaultBindings.entries) {
      defaults[entry.key] = LogicalKeySet.fromSet(entry.value.toSet());
    }
    return AppSettingsState(keybindings: defaults);
  }

  Future<void> _load() async {
    final all = await _repo.readAll();
    state = AppSettingsState(
      theme: _enumFromString(all['theme'], AppTheme.values, AppTheme.dark),
      externalEditorPath: all['external_editor_path'] as String?,
      defaultPullStrategy: _enumFromString(
        all['default_pull_strategy'],
        DefaultPullStrategy.values,
        DefaultPullStrategy.merge,
      ),
      commitSignoffDefault: (all['commit_signoff_default'] as bool?) ?? false,
      gpgSignByDefault: (all['gpg_sign_by_default'] as bool?) ?? false,
      githubClientId: all['github_client_id'] as String?,
      autoUpdateCheck: (all['auto_update_check'] as bool?) ?? true,
      autoRefresh: (all['auto_refresh'] as bool?) ?? true,
      confirmPushPull: (all['confirm_push_pull'] as bool?) ?? true,
      fileListsAsTree: (all['file_lists_as_tree'] as bool?) ?? false,
      graphDensity: _enumFromString(
        all['graph_density'],
        GraphDensity.values,
        GraphDensity.comfortable,
      ),
      reduceMotion: (all['reduce_motion'] as bool?) ?? false,
      gravatarPictures: (all['gravatar_pictures'] as bool?) ?? true,
      keybindings: _withNewDefaults(_decodeBindings(all['keybindings'])),
      gitIdentities: _decodeIdentities(all['git_identities']),
      authRepoBindings: _decodeStringMap(all['auth_repo_bindings']),
      pinnedBranches: _decodeStringListMap(all['pinned_branches']),
      branchDrawerPinned: (all['branch_drawer_pinned'] as bool?) ?? false,
      openedCommitHeight:
          (all['opened_commit_height'] as num?)?.toDouble() ??
          AppSettingsState.defaultOpenedCommitHeight,
    );
  }

  /// Pins/unpins [fullName] for [repoId]; an empty list drops the repo key.
  Future<void> togglePinnedBranch(String repoId, String fullName) async {
    final next = <String, List<String>>{
      for (final e in state.pinnedBranches.entries)
        e.key: List<String>.from(e.value),
    };
    final list = next.putIfAbsent(repoId, () => <String>[]);
    if (!list.remove(fullName)) list.add(fullName);
    if (list.isEmpty) next.remove(repoId);
    state = state.copyWith(pinnedBranches: next);
    await _repo.put('pinned_branches', next);
  }

  Map<String, List<String>> _decodeStringListMap(dynamic v) {
    if (v is! Map) return const {};
    final result = <String, List<String>>{};
    v.forEach((k, val) {
      if (k is String && val is List) {
        final items = val.whereType<String>().toList();
        if (items.isNotEmpty) result[k] = items;
      }
    });
    return result;
  }

  Future<void> toggleBranchDrawerPin() async {
    final next = !state.branchDrawerPinned;
    state = state.copyWith(branchDrawerPinned: next);
    await _repo.put('branch_drawer_pinned', next);
  }

  Future<void> setOpenedCommitHeight(double v) async {
    state = state.copyWith(openedCommitHeight: v);
    await _repo.put('opened_commit_height', v);
  }

  Future<void> setAuthBinding(String repoId, String? profileId) async {
    final next = Map<String, String>.from(state.authRepoBindings);
    if (profileId == null) {
      next.remove(repoId);
    } else {
      next[repoId] = profileId;
    }
    state = state.copyWith(authRepoBindings: next);
    await _repo.put('auth_repo_bindings', next);
  }

  Map<String, String> _decodeStringMap(dynamic v) {
    if (v is! Map) return const {};
    final result = <String, String>{};
    v.forEach((k, val) {
      if (k is String && val is String) result[k] = val;
    });
    return result;
  }

  Future<void> setTheme(AppTheme v) async {
    state = state.copyWith(theme: v);
    await _repo.put('theme', v.name);
  }

  Future<void> setGraphDensity(GraphDensity v) async {
    state = state.copyWith(graphDensity: v);
    await _repo.put('graph_density', v.name);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setReduceMotion(bool v) async {
    state = state.copyWith(reduceMotion: v);
    await _repo.put('reduce_motion', v);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setGravatarPictures(bool v) async {
    state = state.copyWith(gravatarPictures: v);
    await _repo.put('gravatar_pictures', v);
  }

  Future<void> setExternalEditorPath(String? v) async {
    state = state.copyWith(externalEditorPath: v);
    await _repo.put('external_editor_path', v);
  }

  Future<void> setDefaultPullStrategy(DefaultPullStrategy v) async {
    state = state.copyWith(defaultPullStrategy: v);
    await _repo.put('default_pull_strategy', v.name);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setCommitSignoffDefault(bool v) async {
    state = state.copyWith(commitSignoffDefault: v);
    await _repo.put('commit_signoff_default', v);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setAutoRefresh(bool v) async {
    state = state.copyWith(autoRefresh: v);
    await _repo.put('auto_refresh', v);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setConfirmPushPull(bool v) async {
    state = state.copyWith(confirmPushPull: v);
    await _repo.put('confirm_push_pull', v);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setFileListsAsTree(bool v) async {
    state = state.copyWith(fileListsAsTree: v);
    await _repo.put('file_lists_as_tree', v);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setGpgSignByDefault(bool v) async {
    state = state.copyWith(gpgSignByDefault: v);
    await _repo.put('gpg_sign_by_default', v);
  }

  Future<void> setGithubClientId(String? v) async {
    state = state.copyWith(githubClientId: v);
    await _repo.put('github_client_id', v);
  }

  // Positional bool retained so the method can be used as a void Function(bool)
  // tear-off for a Switch's onChanged callback in the settings UI.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setAutoUpdateCheck(bool v) async {
    state = state.copyWith(autoUpdateCheck: v);
    await _repo.put('auto_update_check', v);
  }

  /// Gives [action] the combination [keys]. An action that had it is left
  /// without one, because a combination can only do one thing.
  Future<void> setKeybinding(String action, LogicalKeySet keys) async {
    final next = Map<String, LogicalKeySet>.from(state.keybindings)
      ..removeWhere((_, other) => _sameKeys(other, keys));
    next[action] = keys;
    state = state.copyWith(keybindings: next);
    await _repo.put('keybindings', _encodeBindings(next));
  }

  Future<void> addGitIdentity(GitIdentity identity) async {
    final next = [...state.gitIdentities, identity];
    state = state.copyWith(gitIdentities: next);
    await _repo.put('git_identities', next.map((i) => i.toJson()).toList());
  }

  Future<void> removeGitIdentity(int index) async {
    if (index < 0 || index >= state.gitIdentities.length) return;
    final next = [...state.gitIdentities]..removeAt(index);
    state = state.copyWith(gitIdentities: next);
    await _repo.put('git_identities', next.map((i) => i.toJson()).toList());
  }

  List<GitIdentity> _decodeIdentities(dynamic v) {
    if (v is! List) return const [];
    return v
        .map(GitIdentity.fromJson)
        .whereType<GitIdentity>()
        .toList(growable: false);
  }

  LogicalKeySet? defaultKeybinding(String action) =>
      _defaults().keybindings[action];

  /// The action, other than [action], that already has the combination [keys].
  String? otherActionWith(LogicalKeySet keys, String action) {
    for (final MapEntry(key: other, :value) in state.keybindings.entries) {
      if (other != action && _sameKeys(value, keys)) return other;
    }
    return null;
  }

  T _enumFromString<T extends Enum>(dynamic v, List<T> values, T fallback) {
    if (v is! String) return fallback;
    return values.firstWhere((e) => e.name == v, orElse: () => fallback);
  }

  Map<String, LogicalKeySet>? _decodeBindings(dynamic v) {
    if (v is! Map) return null;
    final result = <String, LogicalKeySet>{};
    v.forEach((key, value) {
      if (key is String && value is List) {
        final keys = value
            .whereType<int>()
            .map(LogicalKeyboardKey.findKeyByKeyId)
            .whereType<LogicalKeyboardKey>()
            .toSet();
        if (keys.isEmpty) return;
        final combination = LogicalKeySet.fromSet(keys);
        // An older version took a plain letter too, which could then not be
        // typed any more.
        if (isShortcut(combination)) result[key] = combination;
      }
    });
    return result;
  }

  /// Adds to the [saved] bindings the defaults of actions they do not know,
  /// because they come from an older version. A default whose keys the user
  /// already uses is left out: theirs stays, and the action has none.
  Map<String, LogicalKeySet> _withNewDefaults(
    Map<String, LogicalKeySet>? saved,
  ) {
    final result = {...?saved};
    for (final entry in _defaults().keybindings.entries) {
      if (result.containsKey(entry.key)) continue;
      if (result.values.any((keys) => _sameKeys(keys, entry.value))) continue;
      result[entry.key] = entry.value;
    }
    return result;
  }

  /// Left and right modifiers count as the same key.
  static bool _sameKeys(LogicalKeySet a, LogicalKeySet b) => setEquals(
    LogicalKeyboardKey.collapseSynonyms(a.keys),
    LogicalKeyboardKey.collapseSynonyms(b.keys),
  );

  Map<String, List<int>> _encodeBindings(Map<String, LogicalKeySet> b) {
    return {
      for (final entry in b.entries)
        entry.key: entry.value.keys.map((k) => k.keyId).toList(),
    };
  }
}
