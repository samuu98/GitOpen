import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';

class _FakeUpdater implements AppUpdater {
  _FakeUpdater({this.digest = 'ab'});
  final String? digest;
  final download = Completer<void>();
  int installs = 0;
  late void Function(double) progress;

  @override
  Future<AppRelease?> checkForUpdate(String currentVersion) async =>
      AppRelease(version: '9.9.9', assets: [_asset]);

  ReleaseAsset get _asset => ReleaseAsset(
    name: 'setup.exe',
    downloadUrl: 'https://example.com',
    sizeBytes: 1,
    sha256: digest,
  );

  @override
  ReleaseAsset? installerAssetFor(AppRelease release) => release.assets.first;

  @override
  Future<void> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
  }) async {
    installs++;
    progress = onProgress!;
    await download.future;
    onPhase!(UpdatePhase.verifying);
  }
}

void main() {
  late int quits;
  setUp(() => quits = 0);

  UpdateController controllerFor(_FakeUpdater updater) {
    final controller = UpdateController(
      updater: updater,
      currentVersion: () async => '1.0.0',
      quit: () async => quits++,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('one update at a time, then the app quits', () async {
    final updater = _FakeUpdater();
    final controller = controllerFor(updater);
    await controller.check();
    final first = controller.install();
    await controller.install();
    await controller.check();
    expect(updater.installs, 1);

    updater.progress(0.424);
    expect(controller.state.phase, UpdatePhase.downloading);
    expect(controller.state.progress, 0.42);

    updater.download.complete();
    await first;
    expect(quits, 1);
    expect(controller.state.phase, UpdatePhase.restarting);
    await controller.install();
    expect(updater.installs, 1);
  });

  test('a failure keeps the app open, says why and can be retried', () async {
    final updater = _FakeUpdater();
    final controller = controllerFor(updater);
    await controller.check();
    updater.download.completeError(Exception('refused'));
    await controller.install();
    expect(quits, 0);
    expect(controller.state.phase, UpdatePhase.failed);
    expect(controller.state.message, contains('refused'));
    expect(controller.state.installer, isNotNull);
  });

  test('a quiet check leaves why the last update failed', () async {
    final controller = controllerFor(_FakeUpdater());
    final check = controller.check(quiet: true);
    controller.reportFailedInstall('GitOpen was not updated.');
    await check;
    expect(controller.state.phase, UpdatePhase.failed);
    expect(controller.state.message, 'GitOpen was not updated.');
    expect(controller.state.installer, isNotNull);
  });

  test('without a published digest it offers the release page', () async {
    final updater = _FakeUpdater(digest: null);
    final controller = controllerFor(updater);
    await controller.check();
    expect(controller.state.update, isNotNull);
    expect(controller.state.installer, isNull);
    expect(controller.state.message, contains('release page'));
    await controller.install();
    expect(updater.installs, 0);
  });
}
