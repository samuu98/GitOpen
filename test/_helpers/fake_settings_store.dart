import 'package:gitopen/application/settings/settings_store.dart';

/// Settings without a database behind them.
class FakeSettingsStore implements SettingsStore {
  @override
  Future<Map<String, dynamic>> readAll() async => const {};
  @override
  Future<void> put(String key, dynamic value) async {}
}
