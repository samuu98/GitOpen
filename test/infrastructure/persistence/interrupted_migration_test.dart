import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' hide Database;

/// Stops the database after [allowed] statements, as if the process died: every
/// later statement, commit and rollback fails too.
class _PowerCut extends QueryInterceptor {
  _PowerCut(this.allowed);
  final int allowed;
  int _seen = 0;
  bool get happened => _seen > allowed;

  Future<T> _step<T>(Future<T> Function() run) =>
      ++_seen > allowed ? Future.error(StateError('power cut')) : run();

  @override
  Future<bool> ensureOpen(QueryExecutor executor, QueryExecutorUser user) =>
      executor.ensureOpen(_InterceptedUser(user, this));

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _step(() => executor.runCustom(statement, args));

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _step(() => executor.runSelect(statement, args));

  @override
  Future<void> commitTransaction(TransactionExecutor inner) =>
      _step(inner.send);

  @override
  Future<void> rollbackTransaction(TransactionExecutor inner) =>
      _step(inner.rollback);
}

class _InterceptedUser implements QueryExecutorUser {
  _InterceptedUser(this._inner, this._interceptor);
  final QueryExecutorUser _inner;
  final _PowerCut _interceptor;

  @override
  int get schemaVersion => _inner.schemaVersion;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {
    await _inner.beforeOpen(executor.interceptWith(_interceptor), details);
    // The migration is over but its version number is not saved yet.
    await _interceptor._step(() async {});
  }
}

const _v1 = [
  '''
  CREATE TABLE repositories (
    id TEXT NOT NULL PRIMARY KEY, path TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL, color TEXT NULL,
    last_opened_utc TEXT NOT NULL, tab_order INTEGER NOT NULL,
    created_utc TEXT NOT NULL)''',
  '''
  CREATE TABLE settings (
    key TEXT NOT NULL PRIMARY KEY, value_json TEXT NOT NULL)''',
  '''
  INSERT INTO repositories VALUES ('r1', '/tmp/a', 'a', NULL,
    '2026-01-01T00:00:00.000Z', 5, '2026-01-01T00:00:00.000Z')''',
  "INSERT INTO settings VALUES ('theme', '\"light\"')",
];
const _v2 = [
  ..._v1,
  '''
  CREATE TABLE activity_log (
    id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, op_id TEXT NOT NULL,
    kind TEXT NOT NULL, label TEXT NOT NULL, repo_id TEXT NULL,
    status TEXT NOT NULL, started_at TEXT NOT NULL, finished_at TEXT NULL,
    stderr TEXT NULL, error_message TEXT NULL)''',
  '''
  INSERT INTO activity_log (op_id, kind, label, status, started_at)
    VALUES ('o1', 'fetch', 'Fetch', 'success', '2026-01-01T00:00:00.000Z')''',
];
const _v3 = [
  ..._v2,
  '''
  CREATE TABLE folders (
    id TEXT NOT NULL PRIMARY KEY, name TEXT NOT NULL, parent_id TEXT NULL,
    sort_order INTEGER NOT NULL, collapsed INTEGER NOT NULL DEFAULT 0,
    created_utc TEXT NOT NULL)''',
  'ALTER TABLE repositories ADD COLUMN parent_folder_id TEXT NULL',
  '''
  INSERT INTO folders VALUES ('f1', 'Work', NULL, 0, 0,
    '2026-01-01T00:00:00.000Z')''',
  "UPDATE repositories SET parent_folder_id = 'f1'",
];

void main() {
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('gitopen_migrate_');
    addTearDown(() async {
      for (var i = 0; i < 20; i++) {
        try {
          return dir.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows releases a closed file a moment later.
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    });
  });

  void seed(List<String> statements, int version) {
    // A new file each time: Windows may still hold the previous one.
    file = File(p.join(dir.path, 'state${dir.listSync().length}.db'));
    final raw = sqlite3.open(file.path);
    statements.forEach(raw.execute);
    raw
      ..execute('PRAGMA user_version = $version')
      ..close();
  }

  /// Opens the file with the power cut; true when it hit before the end.
  Future<bool> interruptAfter(int statements) async {
    final cut = _PowerCut(statements);
    final raw = sqlite3.open(file.path);
    final db = AppDatabase.forTesting(
      NativeDatabase.opened(raw).interceptWith(cut),
    );
    try {
      await db.customSelect('SELECT 1').get();
    } on Object {
      // The process is gone.
    }
    // What the journal does at the next open when the process has died.
    if (!raw.autocommit) raw.execute('ROLLBACK');
    raw.close();
    return cut.happened;
  }

  Future<void> expectUsable(int version) async {
    final db = AppDatabase.forTesting(NativeDatabase(file));
    final repos = await db.select(db.repositories).get();
    expect(await db.select(db.folders).get(), hasLength(version == 3 ? 1 : 0));
    expect(
      await db.select(db.activityLog).get(),
      hasLength(version >= 2 ? 1 : 0),
    );
    if (version > 0) {
      expect(repos.single.tabOrder, 5);
      expect(repos.single.parentFolderId, version == 3 ? 'f1' : null);
      final settings = await db.select(db.settings).get();
      expect(settings.single.valueJson, '"light"');
    }
    await db.close();
  }

  final versions = {0: <String>[], 1: _v1, 2: _v2, 3: _v3};
  for (final MapEntry(key: version, value: statements) in versions.entries) {
    test('from v$version, interrupted at any statement', () async {
      var cuts = 0;
      for (;;) {
        seed(statements, version);
        final interrupted = await interruptAfter(cuts);
        await expectUsable(version);
        if (!interrupted) break;
        cuts++;
      }
      // v3 is current, so its only statement is the query itself.
      expect(cuts, version == 3 ? greaterThan(0) : greaterThan(2));
    });
  }

  test('a column left behind by an interrupted older upgrade', () async {
    seed([
      ..._v2,
      'ALTER TABLE repositories ADD COLUMN parent_folder_id TEXT NULL',
    ], 2);
    await expectUsable(2);
  });
}
