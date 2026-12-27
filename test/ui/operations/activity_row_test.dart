import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/operations/activity_panel.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/operations.dart';

class _Picker implements FolderPicker {
  int requests = 0;

  @override
  Future<String?> pickFolder(String title) async {
    requests++;
    return null;
  }
}

void main() {
  const repo = RepoLocation(RepoId('t'), 'unused', 'test');

  testWidgets(
    'a saved point can still be copied from Activity without a toast',
    (
      tester,
    ) async {
      final picker = _Picker();
      final operations = OperationsNotifier(InMemoryActivityLog())
        ..add(
          'Create branch tide',
          ActionRecord()..point = 'saved',
          repo: repo,
          startedAt: DateTime(2026),
          quiet: true,
        );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeWorkspaceIdProvider.overrideWith((_) => repo.id),
            operationsProvider.overrideWith((_) => operations),
            folderPickerProvider.overrideWithValue(picker),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: ActivityPanel()),
          ),
        ),
      );
      final entry = find.textContaining('Create branch tide in test');
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recover to a new place…'));
      await tester.pump();
      expect(picker.requests, 1);
      expect(find.text('Undo'), findsOneWidget);
    },
  );

  testWidgets('only the start that waits says how to take it back', (
    tester,
  ) async {
    final start = DateTime.now().subtract(const Duration(seconds: 5));
    final operations = OperationsNotifier(InMemoryActivityLog())
      ..add('Fetch', ActionRecord(), repo: repo, startedAt: start, quiet: true);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    final point = RestorePoint(
      id: 'point',
      action: 'Merge topic',
      createdAt: DateTime.now().toUtc(),
      complete: false,
    );
    operations.add(
      'Merge topic',
      ActionRecord(),
      repo: repo,
      startedAt: point.createdAt.toLocal(),
      quiet: true,
      error: 'Merge conflict in 1 file. Solve it to go on.',
    );
    Future<void> show(RestorePoint? waiting) async {
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            activeWorkspaceIdProvider.overrideWith((_) => repo.id),
            operationsProvider.overrideWith((_) => operations),
            waitingPointProvider(repo).overrideWith((_) async => waiting),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: ActivityPanel()),
          ),
        ),
      );
      await tester.pump();
    }

    await show(point);
    expect(find.textContaining('Fetch in test'), findsOneWidget);
    expect(find.textContaining('Merge conflict in 1 file'), findsOneWidget);
    expect(find.text('Abort takes it back'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });
}
