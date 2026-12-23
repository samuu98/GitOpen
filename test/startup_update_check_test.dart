import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/main.dart';

class _SlowSettings implements SettingsStore {
  final saved = Completer<Map<String, dynamic>>();

  @override
  Future<Map<String, dynamic>> readAll() => saved.future;
  @override
  Future<void> put(String key, dynamic value) async {}
}

class _CountingUpdater extends GitHubReleaseUpdater {
  int checks = 0;

  @override
  Future<String?> checkForUpdates(String currentVersion) async {
    checks++;
    return null;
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
}
