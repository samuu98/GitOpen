import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/operations/activity_log_store.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/operations/activity_log_repository.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';
import '../../_helpers/in_memory_db.dart';

final class _DelayedLogStore implements ActivityLogStore {
  final recentResult = Completer<List<RunningOperation>>();

  @override
  Future<void> clearCompleted() async {}

  @override
  Future<List<RunningOperation>> recent({int limit = 50}) =>
      recentResult.future;

  @override
  Future<void> upsert(RunningOperation op) async {}
}

/// An activity log whose reads and writes can be waited for.
final class _Log implements ActivityLogStore {
  _Log(AppDatabase db) : _log = ActivityLogRepository(db);

  final ActivityLogRepository _log;
  final _pending = <Future<void>>[];

  Future<T> _kept<T>(Future<T> work) {
    _pending.add(work);
    return work;
  }

  /// Once all that was asked is done.
  Future<void> settled() async {
    while (_pending.isNotEmpty) {
      final asked = [..._pending];
      _pending.clear();
      await Future.wait(asked);
    }
  }

  @override
  Future<void> clearCompleted() => _kept(_log.clearCompleted());

  @override
  Future<List<RunningOperation>> recent({int limit = 50}) =>
      _kept(_log.recent(limit: limit));

  @override
  Future<void> upsert(RunningOperation op) => _kept(_log.upsert(op));
}

void main() {
  test(
    'hydration does not discard an operation started concurrently',
    () async {
      final store = _DelayedLogStore();
      final notifier = OperationsNotifier(store);
      final id = notifier.start(OpKind.other, 'Opening repository');

      store.recentResult.complete(const []);
      await Future<void>.delayed(Duration.zero);
      notifier.finishSuccess(id);

      expect(notifier.state, hasLength(1));
      expect(notifier.state.single.id, id);
      expect(notifier.state.single.status, OperationStatus.success);
    },
  );

  test('start + finishSuccess transitions state and persists', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled(); // hydrate
    final id = notifier.start(OpKind.fetch, 'Fetching origin');
    expect(notifier.state, hasLength(1));
    expect(notifier.state.first.status, OperationStatus.running);
    notifier.finishSuccess(id);
    expect(notifier.state.first.status, OperationStatus.success);
    await log.settled(); // upsert
    await db.close();
  });

  test('start prepends new operations (most-recent-first)', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final first = notifier.start(OpKind.fetch, 'first');
    final second = notifier.start(OpKind.push, 'second');
    expect(notifier.state, hasLength(2));
    expect(notifier.state.first.id, second);
    expect(notifier.state.last.id, first);
    await log.settled();
    await db.close();
  });

  test('start returns unique ids', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final ids = {
      notifier.start(OpKind.fetch, 'a'),
      notifier.start(OpKind.fetch, 'b'),
      notifier.start(OpKind.fetch, 'c'),
    };
    expect(ids, hasLength(3));
    await log.settled();
    await db.close();
  });

  test('updateProgress sets fraction and phase', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final id = notifier.start(OpKind.clone, 'Cloning');
    notifier.updateProgress(id, 0.42, 'Receiving objects');
    final op = notifier.state.firstWhere((o) => o.id == id);
    expect(op.progress, 0.42);
    expect(op.phase, 'Receiving objects');
    await log.settled();
    await db.close();
  });

  test('appendStderr accumulates lines in order', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final id = notifier.start(OpKind.push, 'Pushing');
    notifier
      ..appendStderr(id, 'line 1')
      ..appendStderr(id, 'line 2');
    final op = notifier.state.firstWhere((o) => o.id == id);
    expect(op.stderrTail, ['line 1', 'line 2']);
    await log.settled();
    await db.close();
  });

  test('appendStderr caps the tail at 50 lines, dropping the oldest', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final id = notifier.start(OpKind.push, 'Pushing');
    for (var i = 0; i < 60; i++) {
      notifier.appendStderr(id, 'line $i');
    }
    final op = notifier.state.firstWhere((o) => o.id == id);
    expect(op.stderrTail, hasLength(50));
    expect(op.stderrTail.first, 'line 10');
    expect(op.stderrTail.last, 'line 59');
    await log.settled();
    await db.close();
  });

  test('finishFailure records status, finishedAt and error message', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final id = notifier.start(OpKind.pull, 'Pulling');
    notifier.finishFailure(id, 'network down');
    final op = notifier.state.firstWhere((o) => o.id == id);
    expect(op.status, OperationStatus.failed);
    expect(op.errorMessage, 'network down');
    expect(op.finishedAt, isNotNull);
    await log.settled();
    await db.close();
  });

  test('cancel marks the operation cancelled', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final id = notifier.start(OpKind.fetch, 'Fetching');
    notifier.cancel(id);
    final op = notifier.state.firstWhere((o) => o.id == id);
    expect(op.status, OperationStatus.cancelled);
    expect(op.finishedAt, isNotNull);
    await log.settled();
    await db.close();
  });

  test('cancel leaves a finished operation alone', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    var cancelled = false;
    final id = notifier.start(
      OpKind.pull,
      'Fetching',
      onCancel: () => cancelled = true,
    );
    notifier
      ..finishSuccess(id)
      ..cancel(id);
    expect(cancelled, isFalse);
    expect(notifier.state.single.status, OperationStatus.success);
    await log.settled();
    await db.close();
  });

  test('cancel throws StateError for an unknown id', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    expect(() => notifier.cancel('nope'), throwsStateError);
    await db.close();
  });

  test('clearCompleted keeps running/pending and drops the rest', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final notifier = OperationsNotifier(log);
    await log.settled();
    final running = notifier.start(OpKind.fetch, 'still running');
    final done = notifier.start(OpKind.push, 'finished');
    notifier.finishSuccess(done);
    await notifier.clearCompleted();
    expect(notifier.state, hasLength(1));
    expect(notifier.state.single.id, running);
    expect(notifier.state.single.status, OperationStatus.running);
    await log.settled();
    await db.close();
  });

  test('hydration marks stale running rows as failed on reload', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final first = OperationsNotifier(log);
    await log.settled();
    // A running op left behind from a previous session.
    first.start(OpKind.clone, 'interrupted clone');
    await log.settled(); // insert

    // A fresh notifier on the same DB should treat it as stale -> failed.
    final reloaded = OperationsNotifier(log);
    await log.settled(); // hydrate
    expect(reloaded.state, hasLength(1));
    final op = reloaded.state.single;
    expect(op.status, OperationStatus.failed);
    expect(op.errorMessage, 'Interrupted by app close');
    expect(op.finishedAt, isNotNull);
    await db.close();
  });

  test('hydration preserves already-terminal rows unchanged', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    final first = OperationsNotifier(log);
    await log.settled();
    final id = first.start(OpKind.push, 'done push');
    await log.settled(); // insert
    first.finishSuccess(id);
    await log.settled(); // update

    final reloaded = OperationsNotifier(log);
    await log.settled(); // hydrate
    expect(reloaded.state.single.status, OperationStatus.success);
    expect(reloaded.state.single.errorMessage, isNull);
    await db.close();
  });

  test('an error stored with the name of its class loses it', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    await log.upsert(
      RunningOperation(
        id: 'old',
        kind: OpKind.other,
        label: 'Open repository',
        status: OperationStatus.failed,
        startedAt: DateTime(2026),
        errorMessage: 'Bad state: The folder is gone.',
      ),
    );
    final notifier = OperationsNotifier(log);
    await log.settled();
    expect(notifier.state.single.errorMessage, 'The folder is gone.');
    await log.settled();
    await db.close();
  });

  test('no URL credential is shown or stored', () async {
    final db = newInMemoryDb();
    final log = _Log(db);
    const url = 'https://user:token@host/x.git';
    // A row written before labels were redacted.
    await log.upsert(
      RunningOperation(
        id: 'old',
        kind: OpKind.clone,
        label: 'Cloning $url',
        status: OperationStatus.failed,
        startedAt: DateTime(2026),
        errorMessage: 'fatal: $url',
      ),
    );
    final notifier = OperationsNotifier(log);
    await log.settled();
    final id = notifier.start(OpKind.clone, 'Cloning $url');
    await log.settled();
    notifier
      ..updateProgress(id, null, 'From $url')
      ..finishFailure(id, 'fatal: $url');
    await log.settled();

    for (final op in [...notifier.state, ...await log.recent()]) {
      expect(op.label, 'Cloning https://host/x.git');
      expect(op.errorMessage, 'fatal: https://host/x.git');
      expect(op.phase, isNot(contains('token')));
    }
    expect(notifier.state, hasLength(2));
    await db.close();
  });

  group('undo and redo', () {
    const here = RepoLocation(RepoId('here'), 'C:/here', 'here');
    const there = RepoLocation(RepoId('there'), 'C:/there', 'there');
    late OperationsNotifier notifier;

    setUp(() async {
      final db = newInMemoryDb();
      final log = _Log(db);
      notifier = OperationsNotifier(log);
      await log.settled();
      addTearDown(db.close);
      addTearDown(notifier.dispose);
    });

    String done(String label, {String? point, RepoLocation repo = here}) {
      final record = ActionRecord()..point = point;
      record.started(const ['branch'], repo.path)(0);
      return notifier.add(
        label,
        record,
        repo: repo,
        startedAt: DateTime.now(),
        quiet: false,
      );
    }

    test('take the latest action of the repository with a point', () {
      final first = done('Create branch a', point: '1');
      done('Create branch b', point: '2', repo: there);
      expect(notifier.undoable(here)?.id, first);
      expect(notifier.isFollowed(notifier.undoable(here)!), isFalse);
      expect(notifier.redoable(here), isNull);
      done('Push');
      expect(notifier.undoable(here)?.id, first);
      expect(notifier.isFollowed(notifier.undoable(here)!), isTrue);
    });

    test('go back through the actions and forth again', () {
      final first = done('Create branch a', point: '1');
      final second = done('Create branch b', point: '2');
      expect(notifier.undoable(here)?.id, second);
      notifier.markUndone(second);
      final undone = done('Undo Create branch b', point: '3');
      expect(notifier.undoable(here)?.id, first);
      expect(notifier.isFollowed(notifier.undoable(here)!), isFalse);
      expect(notifier.redoable(here)?.id, undone);
      notifier.markUndone(undone);
      final again = done('Redo Create branch b', point: '4');
      expect(notifier.undoable(here)?.id, again);
      expect(notifier.redoable(here), isNull);
    });

    test('an action after an undo leaves nothing to redo', () {
      notifier.markUndone(done('Create branch a', point: '1'));
      done('Undo Create branch a', point: '2');
      expect(notifier.redoable(here), isNotNull);
      done('Create branch c', point: '3');
      expect(notifier.redoable(here), isNull);
    });

    test('an entry cleared from the list can still be undone', () async {
      final first = done('Create branch a', point: '1');
      await notifier.clearCompleted();
      expect(notifier.state, isEmpty);
      expect(notifier.undoable(here)?.id, first);
      notifier.markUndone(first);
      expect(notifier.undoable(here), isNull);
    });
  });
}
