import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

/// What someone has written and chosen for the next commit of a repository.
@immutable
class CommitDraft {
  const CommitDraft({
    this.message,
    this.amend = false,
    this.signOff,
    this.sign,
  });

  factory CommitDraft.fromJson(Map<String, dynamic> json) => CommitDraft(
    message: json['message'] is String ? json['message'] as String : null,
    amend: json['amend'] == true,
    signOff: json['signOff'] is bool ? json['signOff'] as bool : null,
    sign: json['sign'] is bool ? json['sign'] as bool : null,
  );

  /// Null until something is typed: the field then shows the commit template.
  final String? message;
  final bool amend;

  /// Null follows Settings.
  final bool? signOff;
  final bool? sign;

  CommitDraft copyWith({
    String? message,
    bool? amend,
    bool? signOff,
    bool? sign,
  }) => CommitDraft(
    message: message ?? this.message,
    amend: amend ?? this.amend,
    signOff: signOff ?? this.signOff,
    sign: sign ?? this.sign,
  );

  Map<String, dynamic> toJson() => {
    'message': ?message,
    if (amend) 'amend': true,
    'signOff': ?signOff,
    'sign': ?sign,
  };
}

/// The drafts of all repositories, by the value of their [RepoId]. They live
/// as long as the app and are saved at every change.
class CommitDrafts extends StateNotifier<Map<String, CommitDraft>> {
  CommitDrafts(this._store) : super(const {}) {
    unawaited(_load().then((_) {}, onError: (_) {}));
  }

  static const _key = 'commit_drafts';

  final SettingsStore _store;

  /// Changed before the saved drafts were read: the saved one is older.
  final Set<String> _touched = {};
  bool _loaded = false;
  bool _saving = false;
  bool _stale = false;

  CommitDraft of(RepoId repo) => state[repo.value] ?? const CommitDraft();

  void change(RepoId repo, CommitDraft Function(CommitDraft draft) change) {
    _touched.add(repo.value);
    state = {...state, repo.value: change(of(repo))};
    unawaited(_save());
  }

  void clear(RepoId repo) {
    _touched.add(repo.value);
    state = {...state}..remove(repo.value);
    unawaited(_save());
  }

  Future<void> _load() async {
    if (_loaded) return;
    final saved = (await _store.readAll())[_key];
    if (_loaded || !mounted) return;
    _loaded = true;
    if (saved is! Map<String, dynamic>) return;
    state = {
      for (final MapEntry(:key, :value) in saved.entries)
        if (value is Map<String, dynamic> && !_touched.contains(key))
          key: CommitDraft.fromJson(value),
      ...state,
    };
  }

  /// One write at a time, the last one with the last state.
  Future<void> _save() async {
    _stale = true;
    if (_saving) return;
    _saving = true;
    try {
      while (_stale && mounted) {
        _stale = false;
        // Writing before reading would drop the drafts of other repositories.
        await _load();
        if (!mounted) return;
        await _store.put(_key, {
          for (final MapEntry(:key, :value) in state.entries)
            key: value.toJson(),
        });
      }
    } on Object {
      // The drafts are still in memory; the next change saves them all.
    } finally {
      _saving = false;
    }
  }
}
