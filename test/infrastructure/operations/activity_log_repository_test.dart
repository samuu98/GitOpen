import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_command.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/operations/activity_log_repository.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';

import '../../_helpers/in_memory_db.dart';

void main() {
  late AppDatabase db;
  late ActivityLogRepository log;
  setUp(() {
    db = newInMemoryDb();
    log = ActivityLogRepository(db);
    addTearDown(db.close);
  });

  test('a fast operation leaves one row with its final state', () async {
    final notifier = OperationsNotifier(log);
    addTearDown(notifier.dispose);
    final ids = <String>[];
    for (var i = 0; i < 5; i++) {
      final id = notifier.start(OpKind.fetch, 'Fetch $i');
      notifier
        ..updateProgress(id, 0.5, 'half')
        ..finishSuccess(id);
      ids.add(id);
    }
    await log.recent();
    final rows = await db.select(db.activityLog).get();
    expect(rows.map((r) => r.opId), ids);
    expect(rows.map((r) => r.status).toSet(), {'success'});
    expect(rows.every((r) => r.finishedAt != null), isTrue);
  });

  test('a duplicate of an earlier version shows its final state', () async {
    for (final status in ['running', 'success']) {
      await db.customStatement(
        'INSERT INTO activity_log (op_id, kind, label, status, started_at) '
        "VALUES ('o1', 'fetch', 'Fetch', '$status', "
        "'2026-01-01T00:00:00.000Z')",
      );
    }
    final op = (await log.recent()).single;
    expect(op.status, OperationStatus.success);
    await log.upsert(op);
    expect((await log.recent()).single.status, OperationStatus.success);
  });

  test('what an action ran and its restore point come back, without any '
      'secret', () async {
    const repo = RepoLocation(RepoId('r1'), 'C:/work/tide tables', 'tides');
    await log.upsert(
      RunningOperation(
        id: 'a',
        kind: OpKind.other,
        label: 'Add remote',
        startedAt: DateTime(2026),
        status: OperationStatus.success,
        repo: repo,
        commands: [
          GitCommand(
            const ['remote', 'add', 'o', 'https://lucia:hunter2@example.org/t'],
            folder: repo.path,
            exitCode: 0,
            time: const Duration(milliseconds: 12),
          ),
        ],
        point: 'p1',
        undone: true,
      ),
    );
    final row = await db.select(db.activityLog).getSingle();
    expect(row.toString(), isNot(contains('hunter2')));
    final op = (await log.recent()).single;
    expect(op.repo?.path, repo.path);
    expect(op.repo?.id, repo.id);
    expect(op.point, 'p1');
    expect(op.undone, isTrue);
    expect(op.commands.single.exitCode, 0);
    expect(op.commands.single.time, const Duration(milliseconds: 12));
    expect(op.commands.single.arguments.take(3), ['remote', 'add', 'o']);
  });

  test(
    'rows of 1.15.0, with or without lines of git, are still read',
    () async {
      for (final (i, lines) in [
        '',
        'fatal: no\nhint: try',
        '{not json',
      ].indexed) {
        await db
            .into(db.activityLog)
            .insert(
              ActivityLogCompanion.insert(
                opId: 'old$i',
                kind: OpKind.fetch.name,
                label: 'Fetch',
                status: OperationStatus.failed.name,
                startedAt: DateTime(2026, 1, 3 - i),
                stderr: Value(lines),
              ),
            );
      }
      final ops = await log.recent();
      expect(ops.map((op) => op.id), ['old0', 'old1', 'old2']);
      expect(ops[1].stderrTail, ['fatal: no', 'hint: try']);
      expect(
        ops.every((op) => op.point == null && op.commands.isEmpty),
        isTrue,
      );
    },
  );
}
