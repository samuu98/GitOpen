import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/main.dart';

import '_helpers/fake_settings_store.dart';

class _SlowSettings implements SettingsStore {
  final saved = Completer<Map<String, dynamic>>();

  @override
  Future<Map<String, dynamic>> readAll() => saved.future;
  @override
  Future<void> put(String key, dynamic value) async {}
}

class _CountingUpdater extends GitHubReleaseUpdater {
  _CountingUpdater([this.check]);
  final Future<AppRelease?> Function()? check;
  int checks = 0;

  @override
  Future<AppRelease?> checkForUpdate(String currentVersion) async {
    checks++;
    return check?.call();
  }
}

void main() {
  Future<int> checksWith(void Function(Completer<Map<String, dynamic>>) load) {
    final settings = _SlowSettings();
    final updater = _CountingUpdater();
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith((_) => AppSettingsNotifier(settings)),
        appVersionProvider.overrideWith((_) async => '1.0.0'),
        updaterProvider.overrideWithValue(updater),
      ],
    );
    addTearDown(container.dispose);
    final check = checkForUpdatesAtStartup(container);
    return pumpEventQueue().then((_) async {
      expect(updater.checks, 0, reason: 'the settings are not loaded yet');
      load(settings.saved);
      await check;
      return updater.checks;
    });
  }

  test('the startup check waits for the saved choice and obeys it', () async {
    expect(
      await checksWith((c) => c.complete({'auto_update_check': false})),
      0,
    );
    expect(await checksWith((c) => c.complete({})), 1);
    expect(await checksWith((c) => c.completeError(StateError('db'))), 0);
  });

  Future<ProviderContainer> after(Future<AppRelease?> Function() check) async {
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(
          (_) => AppSettingsNotifier(FakeSettingsStore()),
        ),
        appVersionProvider.overrideWith((_) async => '1.0.0'),
        updaterProvider.overrideWithValue(_CountingUpdater(check)),
      ],
    );
    addTearDown(container.dispose);
    await checkForUpdatesAtStartup(container);
    return container;
  }

  test('what the startup check finds is shown without another one', () async {
    final container = await after(
      () async => const AppRelease(version: '1.1.0', assets: []),
    );
    final flow = container.read(updateControllerProvider);
    expect(flow.update?.version, '1.1.0');
    expect(flow.message, 'Update available: v1.1.0');
  });

  test('a startup check that fails says nothing', () async {
    final container = await after(() async => throw StateError('offline'));
    expect(container.read(updateControllerProvider), const UpdateState());
  });
}
