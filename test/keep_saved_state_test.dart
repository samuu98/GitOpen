import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';
import 'package:gitopen/main.dart';

import '_helpers/in_memory_db.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = newInMemoryDb();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(db.close);
    addTearDown(container.dispose);
  });

  void type(String message) => container
      .read(commitDraftsProvider.notifier)
      .change(const RepoId('a'), (draft) => draft.copyWith(message: message));

  Future<String?> saved() async =>
      (await db.select(db.settings).get()).firstOrNull?.valueJson;

  test('the message just typed is kept when the window closes', () async {
    type('Fix');
    await keepSavedState(container);
    expect(await saved(), '{"a":{"message":"Fix"}}');
  });

  test('the end of the last action is kept when the window closes', () async {
    final operations = container.read(operationsProvider.notifier);
    operations.finishSuccess(operations.start(OpKind.push, 'Pushing'));
    await keepSavedState(container);
    final row = await db.select(db.activityLog).getSingle();
    expect(row.status, 'success');
  });

  test('the message just typed is kept when the repository changes', () async {
    subscribeRepoSwitch(container);
    type('Fix');
    container.read(activeWorkspaceIdProvider.notifier).state = const RepoId(
      'b',
    );
    await pumpEventQueue();
    expect(await saved(), '{"a":{"message":"Fix"}}');
  });
}
