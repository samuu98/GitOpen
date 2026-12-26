import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/sidebar/submodule_row.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/in_memory_db.dart';
import '../../_helpers/repository_validator.dart';

void main() {
  const repo = RepoLocation(RepoId('parent'), 'project', 'project');
  const path = 'vendor/icon set';
  const open = 'Open as workspace';

  Future<ProviderContainer> show(
    WidgetTester tester,
    SubmoduleStatus status,
  ) async {
    final db = newInMemoryDb();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        repositoryValidatorProvider.overrideWithValue(
          const PassThroughRepositoryValidator(),
        ),
        activeWorkspaceIdProvider.overrideWith((ref) => repo.id),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: SubmoduleRow(
              repo: repo,
              submodule: Submodule(
                path: path,
                sha: CommitSha('a' * 40),
                status: status,
              ),
            ),
          ),
        ),
      ),
    );
    return container;
  }

  for (final menu in [false, true]) {
    testWidgets('open a submodule from its ${menu ? 'menu' : 'row'}', (
      tester,
    ) async {
      final container = await show(
        tester,
        menu ? SubmoduleStatus.modified : SubmoduleStatus.upToDate,
      );
      if (menu) {
        await tester.tap(find.text(path), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        expect(find.text('Update'), findsOneWidget);
        expect(find.text(open), findsOneWidget);
      }
      await tester.tap(find.text(menu ? open : path));
      await tester.pumpAndSettle();
      expect(container.read(scrollRequestProvider), isNull);
      final child = container.read(workspaceManagerProvider).single.location;
      expect(child.path, p.join(repo.path, 'vendor', 'icon set'));
      expect(container.read(activeWorkspaceIdProvider), child.id);
    });
  }

  testWidgets('uninitialised submodules only offer initialisation', (
    tester,
  ) async {
    final container = await show(tester, SubmoduleStatus.uninitialized);
    await tester.tap(find.text(path));
    await tester.pumpAndSettle();
    expect(container.read(workspaceManagerProvider), isEmpty);
    expect(container.read(scrollRequestProvider), isNull);
    await tester.tap(find.text(path), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text(open), findsNothing);
    expect(find.text('Init & update'), findsOneWidget);
  });
}
