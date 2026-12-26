import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/services/app_quitter.dart';
import 'package:gitopen/ui/settings/sections/updates_section.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final class _FakeSettingsStore implements SettingsStore {
  @override
  Future<Map<String, dynamic>> readAll() async => {};
  @override
  Future<void> put(String key, dynamic value) async {}
}

const _asset = ReleaseAsset(
  name: 'GitOpen-Setup-9.9.9.exe',
  downloadUrl: 'x',
  sizeBytes: 1,
  sha256: 'ab',
);

final class _FakeUpdater extends GitHubReleaseUpdater {
  int installCalls = 0;

  /// Holds the download open when set.
  Completer<void>? download;

  @override
  Future<AppRelease?> checkForUpdate(String currentVersion) async =>
      const AppRelease(version: '9.9.9', assets: [_asset]);

  @override
  ReleaseAsset? installerAssetFor(AppRelease release) => _asset;

  @override
  Future<void> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
  }) async {
    installCalls++;
    onProgress?.call(0.4);
    await download?.future;
  }
}

/// Whether the settings section is on screen.
final _open = ValueNotifier(true);

Future<void> _pump(
  WidgetTester tester,
  _FakeUpdater updater,
  List<String> quits,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(_FakeSettingsStore()),
        ),
        appVersionProvider.overrideWith((ref) async => '1.0.0'),
        updaterProvider.overrideWithValue(updater),
        appQuitterProvider.overrideWithValue(() async => quits.add('quit')),
      ],
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: _open,
            builder: (_, open, _) =>
                open ? const UpdatesSection() : const SizedBox(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('cancel does not install or quit', (tester) async {
    final updater = _FakeUpdater();
    final quits = <String>[];
    await _pump(tester, updater, quits);

    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AppButton>(find.widgetWithText(AppButton, 'Check now'))
          .kind,
      AppButtonKind.secondary,
    );
    await tester.tap(find.text('Download & install'));
    await tester.pumpAndSettle();

    expect(find.text('Install update & restart'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(updater.installCalls, 0);
    expect(quits, isEmpty);
  });

  testWidgets('confirm installs then quits', (tester) async {
    final updater = _FakeUpdater()..download = Completer<void>();
    final quits = <String>[];
    await _pump(tester, updater, quits);

    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download & install'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update & restart'));
    await tester.pumpAndSettle();

    expect(updater.installCalls, 1);
    expect(quits, isEmpty);
    updater.download!.complete();
    await tester.pumpAndSettle();
    expect(quits, ['quit']);
    expect(find.text('Done'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a download that fails says why and can be tried again', (
    tester,
  ) async {
    final updater = _FakeUpdater()..download = Completer<void>();
    final quits = <String>[];
    await _pump(tester, updater, quits);
    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    final button = find.byType(ProgressButton);
    final atRest = tester.getSize(button);
    await tester.tap(find.text('Download & install'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update & restart'));
    await tester.pumpAndSettle();
    expect(find.text('40%'), findsOneWidget);
    expect(tester.getSize(button), atRest);

    updater.download!.completeError(StateError('connection closed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('connection closed'), findsOneWidget);
    expect(find.text('40%'), findsNothing);
    expect(quits, isEmpty);

    updater.download = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update & restart'));
    await tester.pumpAndSettle();
    expect(updater.installCalls, 2);
    expect(quits, ['quit']);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('closing settings does not stop the update', (tester) async {
    addTearDown(() => _open.value = true);
    final updater = _FakeUpdater()..download = Completer<void>();
    final quits = <String>[];
    await _pump(tester, updater, quits);

    await tester.tap(find.text('Check now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download & install'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update & restart'));
    await tester.pumpAndSettle();

    _open.value = false;
    await tester.pump();
    expect(find.byType(UpdatesSection), findsNothing);
    _open.value = true;
    await tester.pump();
    expect(find.text('40%'), findsOneWidget);
    await tester.tap(find.text('40%'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Install update & restart'), findsNothing);

    _open.value = false;
    await tester.pump();
    updater.download!.complete();
    await tester.pumpAndSettle();
    expect(updater.installCalls, 1);
    expect(quits, ['quit']);
  });
}
