import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/shell/repo_selector.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';

class _Picker implements FolderPicker {
  _Picker(this.path);
  final String path;

  @override
  Future<String?> pickFolder(String title) async => path;
}

void main() {
  late Directory root;

  setUpAll(() async {
    await loadAppFonts();
    root = Directory.systemTemp.createTempSync('gitopen_welcome');
    void git(List<String> args) {
      final result = Process.runSync('git', [
        '-c', 'user.name=Ada', '-c', 'user.email=ada@meridian.dev', //
        '-C', '${root.path}/known', ...args,
      ]);
      if (result.exitCode != 0) throw StateError('$args: ${result.stderr}');
    }

    Directory('${root.path}/known').createSync();
    Directory('${root.path}/fresh').createSync();
    git(['init', '-q', '-b', 'main']);
    git(['commit', '-q', '--allow-empty', '-m', 'First step']);
  });
  tearDownAll(() {
    if (Platform.isWindows) {
      Process.runSync('attrib', ['-R', '${root.path}\\*', '/S', '/D']);
    }
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      stderr.writeln('repositories not removed: $e');
    }
  });

  final doings = <String, (String, Future<void> Function(AppWindow app))>{
    'opened': ('known', (app) => app.tap(find.text('Open repository'))),
    'created': ('fresh', (app) => app.tap(find.text('Create'))),
    'cloned': (
      'copy',
      (app) async {
        await app.tap(find.text('Clone'));
        final fields = find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(TextField),
        );
        await app.tester.enterText(
          fields.at(0),
          Uri.directory('${root.path}/known').toString(),
        );
        await app.tester.enterText(fields.at(1), root.path);
        await app.tester.enterText(fields.at(2), 'copy');
        await app.tester.pump();
        await app.tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('Clone'),
          ),
        );
      },
    ),
  };
  for (final MapEntry(key: how, value: (name, act)) in doings.entries) {
    testWidgets('a repository $how here is in the selector at once', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final app = await AppWindow.open(
          tester,
          size: const Size(1440, 900),
          theme: AppTheme.light,
          overrides: [
            folderPickerProvider.overrideWithValue(
              _Picker('${root.path}/$name'),
            ),
          ],
        );
        await app.waitFor(find.text('Open repository'));
        await act(app);
        for (
          var i = 0;
          i < 400 && app.container.read(activeWorkspaceIdProvider) == null;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await app.waitFor(find.byType(RepoSelector));
        await app.press(LogicalKeyboardKey.keyT, control: true);
        expect(
          find.descendant(
            of: find.byType(RepoTreePopover),
            matching: find.text(name),
          ),
          findsOneWidget,
        );
        await app.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
