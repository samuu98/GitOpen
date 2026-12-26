import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

class _Store implements SettingsStore {
  final Map<String, dynamic> saved = {};
  final List<Object?> writes = [];
  bool broken = false;

  /// What the disk is waited for.
  Future<void>? disk;

  @override
  Future<Map<String, dynamic>> readAll() async => {...saved};

  @override
  Future<void> put(String key, dynamic value) async {
    writes.add(value);
    await disk;
    if (broken) throw StateError('disk');
    saved[key] = value;
  }

  Map<String, dynamic> get drafts =>
      saved['commit_drafts'] as Map<String, dynamic>? ?? {};
}

const _a = RepoId('a');
const _b = RepoId('b');

void main() {
  void type(CommitDrafts drafts, RepoId repo, String message) =>
      drafts.change(repo, (draft) => draft.copyWith(message: message));

  test('typing writes once, a little after the last key', () {
    fakeAsync((async) {
      final store = _Store();
      final drafts = CommitDrafts(store);
      for (final text in ['F', 'Fi', 'Fix']) {
        type(drafts, _a, text);
        async.elapse(const Duration(milliseconds: 100));
      }
      expect(store.writes, isEmpty);
      async.elapse(const Duration(seconds: 1));
      expect(store.writes, hasLength(1));
      expect(store.drafts, {
        'a': {'message': 'Fix'},
      });
      drafts.dispose();
    });
  });

  test('a flush writes at once, also behind a write under way', () {
    fakeAsync((async) {
      final store = _Store();
      final disk = Completer<void>();
      final drafts = CommitDrafts(store);
      store.disk = disk.future;
      type(drafts, _a, 'one');
      unawaited(drafts.flush());
      async.flushMicrotasks();
      type(drafts, _a, 'two');
      var kept = false;
      unawaited(drafts.flush().then((_) => kept = true));
      async.flushMicrotasks();
      expect(kept, isFalse);
      disk.complete();
      async.flushMicrotasks();
      expect(kept, isTrue);
      expect(store.drafts['a'], {'message': 'two'});
      drafts.dispose();
    });
  });

  test('a draft does not come back after its commit', () {
    fakeAsync((async) {
      final store = _Store();
      final drafts = CommitDrafts(store);
      type(drafts, _a, 'Fix');
      type(drafts, _b, 'Other');
      drafts.clear(_a);
      async.flushMicrotasks();
      expect(store.drafts.keys, ['b']);
      async.elapse(const Duration(seconds: 2));
      expect(store.drafts.keys, ['b']);
      drafts.dispose();
    });
  });

  test('what the disk refused is written by the next flush', () {
    fakeAsync((async) {
      final store = _Store()..broken = true;
      final drafts = CommitDrafts(store);
      type(drafts, _a, 'Fix');
      async.elapse(const Duration(seconds: 1));
      expect(store.drafts, isEmpty);
      store.broken = false;
      unawaited(drafts.flush());
      async.flushMicrotasks();
      expect(store.drafts['a'], {'message': 'Fix'});
      drafts.dispose();
    });
  });
}
