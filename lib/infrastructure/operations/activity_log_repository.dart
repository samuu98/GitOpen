import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:gitopen/application/git/git_command.dart';
import 'package:gitopen/application/operations/activity_log_store.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';

class ActivityLogRepository implements ActivityLogStore {
  ActivityLogRepository(this._db);
  final AppDatabase _db;

  Future<void> _last = Future.value();

  /// Runs every access in call order: an operation that ends while its start
  /// is still being saved must find that row.
  Future<T> _serial<T>(Future<T> Function() access) {
    final result = _last.then((_) => access());
    _last = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<void> upsert(RunningOperation op) => _serial(() async {
    final companion = ActivityLogCompanion(
      opId: Value(op.id),
      kind: Value(op.kind.name),
      label: Value(op.label),
      repoId: Value(op.repo?.id.value),
      status: Value(op.status.name),
      startedAt: Value(op.startedAt),
      finishedAt: Value(op.finishedAt),
      stderr: Value(_details(op)),
      errorMessage: Value(op.errorMessage),
    );
    final updated = await (_db.update(
      _db.activityLog,
    )..where((t) => t.opId.equals(op.id))).write(companion);
    if (updated == 0) await _db.into(_db.activityLog).insert(companion);
  });

  @override
  Future<List<RunningOperation>> recent({int limit = 50}) => _serial(() async {
    final rows =
        await (_db.select(_db.activityLog)
              ..orderBy([
                (t) => OrderingTerm.desc(t.startedAt),
                (t) => OrderingTerm.desc(t.id),
              ])
              ..limit(limit))
            .get();
    // Earlier versions could save an operation twice; the later row holds
    // its final state.
    final seen = <String>{};
    return rows.where((row) => seen.add(row.opId)).map(_toOp).toList();
  });

  @override
  Future<void> clearCompleted() => _serial(
    () => (_db.delete(
      _db.activityLog,
    )..where((t) => t.status.isNotIn(['running', 'pending']))).go(),
  );

  /// The first line of the `stderr` column when it holds more than the output
  /// of git: the commands, the restore point and the repository, in JSON. Both
  /// texts come without secrets.
  static const _mark = 'gitopen:';

  String? _details(RunningOperation op) {
    final repo = op.repo;
    final lines = [
      if (op.commands.isNotEmpty || op.point != null)
        _mark +
            jsonEncode({
              'commands': [for (final c in op.commands) c.toJson()],
              'point': op.point,
              'undone': op.undone,
              'path': repo?.path,
              'name': repo?.displayName,
            }),
      ...op.stderrTail,
    ];
    return lines.isEmpty ? null : lines.join('\n');
  }

  RunningOperation _toOp(ActivityLogData row) {
    final lines = [
      for (final line in (row.stderr ?? '').split('\n'))
        if (line.isNotEmpty) line,
    ];
    final details = lines.isNotEmpty && lines.first.startsWith(_mark)
        ? jsonDecode(lines.removeAt(0).substring(_mark.length))
              as Map<String, dynamic>
        : const <String, dynamic>{};
    return RunningOperation(
      id: row.opId,
      kind: OpKind.values.byName(row.kind),
      label: row.label,
      status: OperationStatus.values.byName(row.status),
      startedAt: row.startedAt,
      finishedAt: row.finishedAt,
      stderrTail: lines,
      errorMessage: row.errorMessage,
      quiet: true,
      repo: switch ((row.repoId, details['path'], details['name'])) {
        (final String id, final String path, final String name) => RepoLocation(
          RepoId(id),
          path,
          name,
        ),
        _ => null,
      },
      commands: [
        for (final json in details['commands'] as List? ?? const [])
          GitCommand.fromJson(json as Map<String, dynamic>),
      ],
      point: details['point'] as String?,
      undone: details['undone'] as bool? ?? false,
    );
  }
}
