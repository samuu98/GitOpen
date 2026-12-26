import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/working_copy_panel.dart';

import 'git_sandbox.dart' as sandbox;
import 'in_memory_db.dart';

/// A throwaway repository with one commit, removed after the test.
Future<RepoLocation> throwawayRepo(
  WidgetTester tester,
  Map<String, String> files,
) async {
  final folder = Directory.systemTemp.createTempSync('gitopen-changes-');
  addTearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows may still hold a file of the last command.
    }
  });
  await tester.runAsync(() async {
    await sandbox.git(folder.path, ['init', '-q', '-b', 'main']);
    await sandbox.identify(folder.path);
    await sandbox.git(folder.path, ['config', 'core.autocrlf', 'false']);
    await sandbox.commit(folder.path, files, 'Start');
  });
  return RepoLocation(RepoId.newId(), folder.path, 'throwaway');
}

/// The Changes view over a real repository, with settings in memory.
class ChangesWindow {
  ChangesWindow._(this.tester, this.container);

  factory ChangesWindow.open(
    WidgetTester tester, {
    AppDatabase? db,
    List<Override> overrides = const [],
  }) => ChangesWindow._(
    tester,
    ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db ?? newInMemoryDb()),
        ...overrides,
      ],
    ),
  );

  final WidgetTester tester;
  final ProviderContainer container;

  /// Shows the changes of [repo], or another view when it is null.
  Future<void> show(
    RepoLocation? repo, {
    AppPalette? palette,
    bool reducedMotion = false,
    double textScale = 1,
  }) async {
    if (repo != null) {
      container.read(activeWorkspaceIdProvider.notifier).state = repo.id;
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            fontFamily: AppTypography.family,
            extensions: [
              palette ?? AppPalette.light(),
              const AppSpacing.desktop(),
              const AppRadii.desktop(),
              const AppTypography.desktop(),
              const AppMotion.standard(),
            ],
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reducedMotion,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: repo == null
                ? const Text('Another view')
                : WorkingCopyPanel(repo: repo),
          ),
        ),
      ),
    );
  }

  /// Git can unlink a file before replacing it during a discard or stash.
  bool hasContents(RepoLocation repo, String file, String expected) {
    try {
      return sandbox.read(repo.path, file) == expected;
    } on PathNotFoundException {
      return false;
    }
  }

  /// Lets real git processes finish until [ready], then the animations.
  Future<void> until(bool Function() ready, [String what = '']) async {
    final watch = Stopwatch()..start();
    while (!ready()) {
      if (watch.elapsed > const Duration(seconds: 40)) {
        throw TestFailure('Timed out waiting for $what');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> untilShown(Finder finder) => until(
    () => finder.evaluate().isNotEmpty,
    finder.describeMatch(Plurality.one),
  );

  Future<String> git(RepoLocation repo, List<String> args) async =>
      (await tester.runAsync(() => sandbox.git(repo.path, args)))!;

  /// As the watcher does when something else changed the repository.
  Future<void> reload(RepoLocation repo) async {
    container.invalidate(repoStatusProvider(repo));
    await tester.pump();
  }

  /// The messages of what failed, the newest first.
  List<String> get failures => [
    for (final op in container.read(operationsProvider))
      if (op.status == OperationStatus.failed) op.errorMessage ?? '',
  ];

  String get message => tester
      .widget<EditableText>(
        find.descendant(of: messageField, matching: find.byType(EditableText)),
      )
      .controller
      .text;

  Finder get messageField => find.byType(TextField).last;

  Future<void> press(
    LogicalKeyboardKey key, {
    bool control = false,
    bool shift = false,
  }) async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(seconds: 30));
  }
}
