import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/branch_dropdown.dart';

import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';
import '../../_helpers/screenshot.dart';

const _repo = RepoLocation(RepoId('test'), 'C:/work/app', 'app');

final _discard = RestorePoint(
  id: 'discard',
  action: 'Discard notes.txt',
  createdAt: DateTime(2026, 12, 23, 9, 48),
  complete: true,
);
final _delete = RestorePoint(
  id: 'delete',
  action: 'Delete 2 branches',
  createdAt: DateTime(2026, 12, 22, 18, 5),
  complete: true,
  serverBranches: const {'origin/login': 'a', 'origin/search': 'b'},
);
final _interrupted = RestorePoint(
  id: 'interrupted',
  action: 'Reset to 1a2b3c4',
  createdAt: DateTime(2026, 12, 21, 11, 30),
  complete: false,
);

const _refusal =
    'Nothing was restored, because this changed after the action: notes.txt.';

class _Picker implements FolderPicker {
  String? folder = 'C:/copies';

  @override
  Future<String?> pickFolder(String title) async => folder;
}

void main() {
  setUpAll(loadAppFonts);

  late FakeRestorePoints points;
  late _Picker picker;
  late OperationsNotifier operations;

  setUp(() {
    points = FakeRestorePoints()
      ..onList = (() async => GitSuccess([_discard, _delete, _interrupted]));
    picker = _Picker();
    operations = OperationsNotifier(InMemoryActivityLog());
  });

  /// Opens the dialog from the branch menu.
  Future<void> open(
    WidgetTester tester, {
    bool dark = true,
    double textScale = 1,
    bool settle = true,
  }) async {
    // The smallest window the app allows.
    await tester.binding.setSurfaceSize(const Size(800, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final palette = dark ? AppPalette.dark() : AppPalette.light();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          restorePointsProvider.overrideWithValue(points),
          folderPickerProvider.overrideWithValue(picker),
          operationsProvider.overrideWith((ref) => operations),
        ],
        child: RepaintBoundary(
          key: const Key('shot'),
          child: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                scaffoldBackgroundColor: palette.bg1,
                extensions: [palette, const AppSpacing.desktop()],
              ),
              home: const Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: BranchDropdown(repo: _repo),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Branch actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore points…'));
    settle ? await tester.pumpAndSettle() : await tester.pump();
  }

  Finder row(String action) =>
      find.ancestor(of: find.text(action), matching: find.byType(Row)).first;

  Finder button(String action, String label) => find.descendant(
    of: row(action),
    matching: find.widgetWithText(AppButton, label),
  );

  bool enabled(WidgetTester tester, Finder button) =>
      tester.widget<AppButton>(button).onPressed != null;

  String? focused() {
    final context = FocusManager.instance.primaryFocus?.context;
    return context?.findAncestorWidgetOfExactType<AppButton>()?.label;
  }

  Future<void> tabTo(WidgetTester tester, String label) async {
    for (var i = 0; i < 20 && focused() != label; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(focused(), label);
  }

  /// For when a spinner keeps `pumpAndSettle` from ending.
  Future<void> animate(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('lists the action, when it was, and deleted server branches', (
    tester,
  ) async {
    await open(tester);

    final actions = [_discard, _delete, _interrupted].map((p) => p.action);
    final tops = [
      for (final action in actions) tester.getTopLeft(find.text(action)).dy,
    ];
    expect(tops, [...tops]..sort());
    expect(find.text('2026-12-23 09:48'), findsOneWidget);
    expect(
      find.text('Deleted on the server: origin/login, origin/search'),
      findsOneWidget,
    );
  });

  testWidgets('an empty list says what gets saved', (tester) async {
    points.onList = () async => const GitSuccess([]);
    await open(tester);

    expect(find.text('Nothing to bring back yet'), findsOneWidget);
    expect(find.textContaining('saves a restore point'), findsOneWidget);
  });

  testWidgets('loading, then an error with its reason, then Retry', (
    tester,
  ) async {
    final first = Completer<GitResult<List<RestorePoint>>>();
    points.onList = () => first.future;
    await open(tester, settle: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    first.complete(const GitFailure(GitErrorKind.other, 'disk is gone'));
    await tester.pumpAndSettle();
    expect(find.text('disk is gone'), findsOneWidget);

    points.onList = () async => GitSuccess([_discard]);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Discard notes.txt'), findsOneWidget);
  });

  testWidgets('an interrupted action can only be copied', (tester) async {
    await open(tester);

    expect(find.textContaining('did not finish'), findsOneWidget);
    expect(button('Reset to 1a2b3c4', 'Restore'), findsNothing);
    await tester.tap(button('Reset to 1a2b3c4', 'Copy to a new folder…'));
    await tester.pumpAndSettle();
    expect(points.recovered.single.$1, 'interrupted');
    expect(points.restored, isEmpty);
  });

  testWidgets('the confirmation says what is undone and what stays removed', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(button('Delete 2 branches', 'Restore'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Delete 2 branches\n2026-12-22 18:05'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'origin/login, origin/search stay removed on the server.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(points.restored, isEmpty);

    await tester.tap(button('Delete 2 branches', 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
    await tester.pumpAndSettle();
    expect(points.restored, ['delete']);
    expect(
      operations.state.single.label,
      'Undone on this computer: Delete 2 branches',
    );
  });

  testWidgets('works with the keyboard alone', (tester) async {
    points.onList = () async => GitSuccess([_discard]);
    await open(tester);
    expect(focused(), 'Close');

    await tabTo(tester, 'Restore');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Undo this action?'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(points.restored, ['discard']);
    expect(find.text('Restore points'), findsNothing);
    expect(operations.state.single.label, 'Undone: Discard notes.txt');
  });

  testWidgets('a refusal stays in the dialog and offers the copy', (
    tester,
  ) async {
    points.onRestore = () async =>
        const GitFailure(GitErrorKind.other, _refusal);
    await open(tester);
    await tester.tap(button('Discard notes.txt', 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
    await tester.pumpAndSettle();

    expect(find.textContaining(_refusal), findsOneWidget);
    expect(operations.state, isEmpty, reason: 'told once, in the dialog');

    points.onRecover = () async => const GitSuccess(
      RecoveredData(branches: ['recovered/notes'], folder: 'C:/copies/new'),
    );
    await tester.tap(find.text('Copy to a new folder…').first);
    await tester.pumpAndSettle();
    final (id, folder) = points.recovered.single;
    expect(id, 'discard');
    expect(folder, matches(r'^C:/copies[\\/]gitopen-copy-[\d-]+$'));
    expect(find.textContaining('C:/copies/new'), findsOneWidget);
    expect(find.textContaining('recovered/notes'), findsOneWidget);
    expect(find.textContaining(_refusal), findsNothing);
    expect(operations.state, isEmpty, reason: 'told once, in the dialog');
  });

  testWidgets('a refusal scrolls into view in the smallest window', (
    tester,
  ) async {
    points
      ..onList = (() async => GitSuccess([
        for (var i = 0; i < 20; i++)
          RestorePoint(
            id: '$i',
            action: 'Discard $i.txt',
            createdAt: DateTime(2026, 12, 23, 9, 48),
            complete: true,
          ),
      ]))
      ..onRestore = (() async =>
          const GitFailure(GitErrorKind.other, _refusal));
    await open(tester);
    final outer = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(AppDialog),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    outer.position.jumpTo(outer.position.maxScrollExtent);
    expect(outer.position.pixels, greaterThan(0));
    await tester.pumpAndSettle();
    await tester.tap(button('Discard 4.txt', 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
    await tester.pumpAndSettle();

    expect(find.textContaining(_refusal).hitTestable(), findsOneWidget);
    expect(outer.position.pixels, lessThan(20));
  });

  testWidgets('no copy without a folder, or inside the repository', (
    tester,
  ) async {
    picker.folder = null;
    await open(tester);
    await tester.tap(button('Discard notes.txt', 'Copy to a new folder…'));
    await tester.pumpAndSettle();
    expect(points.recovered, isEmpty);

    for (final folder in ['C:/work/app', 'C:/work/app/lib']) {
      picker.folder = folder;
      await tester.tap(find.text('Copy to a new folder…').last);
      await tester.pumpAndSettle();
      expect(points.recovered, isEmpty);
      expect(find.textContaining('outside this repository'), findsOneWidget);
    }
  });

  testWidgets('one action at a time, also after closing and reopening', (
    tester,
  ) async {
    final running = Completer<GitResult<String>>();
    points.onRestore = () => running.future;
    await open(tester);
    await tester.tap(button('Discard notes.txt', 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    void expectBlocked() {
      for (final action in ['Discard notes.txt', 'Delete 2 branches']) {
        expect(enabled(tester, button(action, 'Restore')), isFalse);
        expect(
          enabled(tester, button(action, 'Copy to a new folder…')),
          isFalse,
        );
      }
    }

    expectBlocked();
    await tester.tap(find.text('Close'));
    await animate(tester);
    expect(find.text('Restore points'), findsNothing);

    await tester.tap(find.byTooltip('Branch actions'));
    await animate(tester);
    await tester.tap(find.text('Restore points…'));
    await animate(tester);
    expectBlocked();

    points.onList = () async => GitSuccess([_delete]);
    running.complete(const GitFailure(GitErrorKind.other, _refusal));
    await tester.pumpAndSettle();
    expect(find.text('Discard notes.txt'), findsNothing, reason: 'reloaded');
    expect(enabled(tester, button('Delete 2 branches', 'Restore')), isTrue);
    expect(operations.state.single.errorMessage, contains(_refusal));
  });

  testWidgets('a copy that ends after closing is told outside the dialog', (
    tester,
  ) async {
    final running = Completer<GitResult<RecoveredData>>();
    points.onRecover = () => running.future;
    await open(tester);
    await tester.tap(button('Discard notes.txt', 'Copy to a new folder…'));
    await tester.pump();
    await tester.tap(find.text('Close'));
    // Still on its way out when the copy ends.
    await tester.pump();
    running.complete(
      const GitSuccess(RecoveredData(branches: [], folder: 'C:/copies/new')),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Branch actions'), findsOneWidget);
    expect(operations.state.single.label, 'New folder: C:/copies/new');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a restore that ends while closing leaves the page behind it', (
    tester,
  ) async {
    final running = Completer<GitResult<String>>();
    points.onRestore = () => running.future;
    await open(tester);
    await tester.tap(button('Discard notes.txt', 'Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Close'));
    await tester.pump();
    running.complete(const GitSuccess('undo'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Branch actions'), findsOneWidget);
    expect(operations.state.single.label, 'Undone: Discard notes.txt');
  });

  group('screenshots', () {
    final shots = PipelineScreenshotComparator('restore-points');

    Future<void> capture(WidgetTester tester, String name) async {
      final previous = goldenFileComparator;
      goldenFileComparator = shots;
      try {
        await expectLater(
          find.byKey(const Key('shot')),
          matchesGoldenFile('$name.png'),
        );
      } finally {
        goldenFileComparator = previous;
      }
      expect(shots.fileFor('$name.png').existsSync(), isTrue);
    }

    Future<void> refuse(WidgetTester tester) async {
      points.onRestore = () async =>
          const GitFailure(GitErrorKind.other, _refusal);
      await tester.tap(button('Discard notes.txt', 'Restore'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
      await tester.pumpAndSettle();
    }

    for (final dark in [true, false]) {
      final theme = dark ? 'dark' : 'light';
      testWidgets('list, confirmation, refusal and copy, $theme', (
        tester,
      ) async {
        await open(tester, dark: dark);
        await capture(tester, 'list-$theme');
        await tester.tap(button('Delete 2 branches', 'Restore'));
        await tester.pumpAndSettle();
        await capture(tester, 'confirm-$theme');
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await refuse(tester);
        await capture(tester, 'refusal-$theme');
        points.onRecover = () async => const GitSuccess(
          RecoveredData(
            branches: ['recovered/20261223T094800Z-1/heads/login'],
            folder: r'C:\copies\gitopen-copy-2026-12-23-101500',
            stashes: 1,
          ),
        );
        await tester.tap(find.text('Copy to a new folder…').first);
        await tester.pumpAndSettle();
        await capture(tester, 'copied-$theme');
      });

      testWidgets('empty and error, $theme', (tester) async {
        points.onList = () async => const GitSuccess([]);
        await open(tester, dark: dark);
        await capture(tester, 'empty-$theme');
        await tester.pumpWidget(const SizedBox());
        points.onList = () async =>
            const GitFailure(GitErrorKind.other, 'fatal: cannot read');
        operations = OperationsNotifier(InMemoryActivityLog());
        await open(tester, dark: dark);
        await capture(tester, 'error-$theme');
      });
    }

    testWidgets('nothing clips at 130% text', (tester) async {
      await open(tester, textScale: 1.3);
      await capture(tester, 'list-130');
      await refuse(tester);
      await capture(tester, 'refusal-130');
      expect(tester.takeException(), isNull);
    });
  });
}
