import 'package:gitopen/infrastructure/auth/auth_storage.dart';

/// Keeps the saved accounts in memory. Reading one of [unreadable] fails, as a
/// file that another program holds does.
class MemoryAuthStorage implements AuthStorage {
  final Map<String, String> values = {};
  final Set<String> unreadable = {};

  @override
  Future<String?> read(String key) async => unreadable.contains(key)
      ? throw UnreadableEntry('$key.bin')
      : values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}
