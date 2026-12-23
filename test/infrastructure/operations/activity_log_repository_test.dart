import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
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
}
