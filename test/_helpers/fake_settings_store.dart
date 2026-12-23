import 'package:gitopen/application/settings/settings_store.dart';

/// Settings without a database behind them.
class FakeSettingsStore implements SettingsStore {
  FakeSettingsStore([this.values = const {}]);

  /// By the name each has in the store.
  final Map<String, dynamic> values;

  @override
  Future<Map<String, dynamic>> readAll() async => values;
  @override
  Future<void> put(String key, dynamic value) async {}
}
