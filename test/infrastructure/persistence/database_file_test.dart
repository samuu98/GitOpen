import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/persistence/database.dart';
import 'package:gitopen/infrastructure/persistence/settings_repository.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the database of the app keeps what is written before it closes',
    () async {
      final folder = Directory.systemTemp.createTempSync('gitopen-db-');
      addTearDown(() => folder.deleteSync(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => folder.path,
      );
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      final first = AppDatabase();
      await SettingsRepository(first).put('theme', 'light');
      await first.close();
      final second = AppDatabase();
      expect(await SettingsRepository(second).readAll(), {'theme': 'light'});
      await second.close();
    },
  );
}
