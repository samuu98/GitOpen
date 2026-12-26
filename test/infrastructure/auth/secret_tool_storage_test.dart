import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/infrastructure/auth/auth_storage.dart';
import 'package:gitopen/infrastructure/auth/dpapi_storage.dart';
import 'package:gitopen/infrastructure/auth/secret_tool_storage.dart';
import 'package:gitopen/infrastructure/auth/secure_auth_profile_store.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late _Keyring keyring;
  late SecureAuthProfileStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('gitopen-keyring-');
    addTearDown(() => temp.deleteSync(recursive: true));
    keyring = _Keyring();
    store = SecureAuthProfileStore(
      storage: SecretToolStorage(
        startProcess: keyring.start,
        timeLimit: const Duration(milliseconds: 200),
      ),
      index: AuthIndexFiles(directory: () async => temp),
    );
  });

  Future<AuthProfile> save([String user = 'octocat']) => store.upsert(
    host: 'github.com',
    username: user,
    spec: AuthHttpsPat(username: user, token: 'ghp_secret'),
  );

  Matcher fails(SecretToolFailure failure) => throwsA(
    isA<SecretToolException>().having((e) => e.failure, 'failure', failure),
  );

  test('only Windows uses DPAPI', () {
    final linux = platformAuthStorage(windows: false);
    expect(linux.secrets, isA<SecretToolStorage>());
    expect(linux.index, isA<AuthIndexFiles>());
    final windows = platformAuthStorage(windows: true);
    expect(windows.secrets, isA<DpapiStorage>());
    expect(windows.index, isA<DpapiStorage>());
  });

  test(
    'saves, reads and deletes; the secret goes through stdin only',
    () async {
      final saved = await save();
      expect(await store.get(saved.id), saved);
      expect(await store.forHost('GitHub.com'), [saved]);
      expect(keyring.items.keys, [saved.id]);
      expect(keyring.launched.join(), isNot(contains('ghp_secret')));
      expect(keyring.launched.join(), isNot(contains('github.com')));
      for (final file in temp.listSync().whereType<File>()) {
        expect(file.readAsStringSync(), isNot(contains('ghp_secret')));
      }

      await store.delete(saved.id);
      expect(keyring.items, isEmpty);
      expect(await store.list(), isEmpty);
    },
  );

  test('tells the failures apart', () async {
    final id = (await save()).id;
    keyring.missing = true;
    await expectLater(store.list(), fails(SecretToolFailure.missingCommand));
    keyring
      ..missing = false
      ..error = 'secret-tool: Cannot autolaunch D-Bus without X11';
    await expectLater(store.list(), fails(SecretToolFailure.unavailable));
    await expectLater(save(), fails(SecretToolFailure.unavailable));
    keyring
      ..error = null
      ..locked = true;
    await expectLater(store.get(id), fails(SecretToolFailure.unlockRefused));
    await expectLater(save(), fails(SecretToolFailure.unlockRefused));
    keyring
      ..locked = false
      ..items.clear();
    expect(await store.get(id), isNull);
    expect(await store.list(), isEmpty);
  });

  test('stops a call that does not answer', () async {
    keyring.hangs = true;
    await expectLater(save(), fails(SecretToolFailure.unavailable));
    expect(keyring.killed, 1);
  });

  test('an unconfirmed deletion keeps the account listed', () async {
    final saved = await save();
    keyring.locked = true;
    await expectLater(
      store.delete(saved.id),
      fails(SecretToolFailure.unlockRefused),
    );
    keyring.locked = false;
    expect(await store.list(), [saved]);
  });

  test(
    'an account whose copy in the first format is gone is deleted',
    () async {
      await AuthIndexFiles(
        directory: () async => temp,
      ).write('gitopen:auth:__index__', '["github.com"]');
      final saved = await save();
      await store.delete(saved.id);
      expect(keyring.items, isEmpty);
      expect(await store.list(), isEmpty);
    },
  );

  test('concurrent saves keep both accounts', () async {
    await Future.wait([save('a'), save('b')]);
    expect((await store.list()).map((a) => a.username), {'a', 'b'});
  });

  test('an interrupted index write keeps the previous index', () async {
    final files = AuthIndexFiles(directory: () async => temp);
    await files.write('index', '["one"]');
    await IOOverrides.runZoned(
      () => expectLater(
        files.write('index', '["one","two"]'),
        throwsA(isA<FileSystemException>()),
      ),
      createFile: (path) => _InterruptedFile(
        Zone.root.run(() => File(path)),
      ),
    );
    expect(await files.read('index'), '["one"]');
    await files.write('index', '["two"]');
    expect(await files.read('index'), '["two"]');
    expect(temp.listSync().map((f) => p.basename(f.path)), ['index.json']);
  });

  test(
    'the real secret-tool stores, returns and removes a value',
    () async {
      final storage = SecretToolStorage();
      final key = 'gitopen-test-${DateTime.now().microsecondsSinceEpoch}';
      try {
        await storage.write(key, '{"a": "b"}');
      } on SecretToolException catch (e) {
        return markTestSkipped('no usable secret service: $e');
      }
      expect(await storage.read(key), '{"a": "b"}');
      await storage.delete(key);
      expect(await storage.read(key), isNull);
    },
    skip: Platform.isLinux ? false : 'secret-tool exists on Linux only',
  );
}

/// Stands in for `secret-tool` and the keyring behind it.
class _Keyring {
  final items = <String, String>{};
  final launched = <String>[];
  bool missing = false;
  bool locked = false;
  bool hangs = false;
  String? error;
  int killed = 0;

  Future<Process> start(String executable, List<String> args) async {
    launched.add(args.join(' '));
    if (missing) throw ProcessException(executable, args, 'not found', 2);
    expect(executable, 'secret-tool');
    expect(args.sublist(args.length - 4, args.length - 1), [
      'application',
      'gitopen',
      'profile',
    ]);
    return _FakeProcess(this, args.first, args.last);
  }

  (int, String) answer(String action, String id, String input) {
    if (error != null) return (1, '');
    final item = items[id];
    if (action == 'search') return (0, item == null ? '' : '[item]\n');
    if (locked) return (1, '');
    switch (action) {
      case 'store':
        items[id] = input;
        return (0, '');
      case 'lookup' when item != null:
        return (0, item);
      case 'clear' when item != null:
        items.remove(id);
        return (0, '');
      default:
        return (1, '');
    }
  }
}

class _FakeProcess implements Process {
  _FakeProcess(this._keyring, String action, String id) {
    final input = StreamController<List<int>>();
    stdin = IOSink(input.sink);
    unawaited(() async {
      final text = await utf8.decodeStream(input.stream);
      if (_keyring.hangs) return;
      final (code, out) = _keyring.answer(action, id, text);
      _out.add(utf8.encode(out));
      _err.add(utf8.encode(_keyring.error ?? ''));
      _finish(code);
    }());
  }

  final _Keyring _keyring;
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final _exit = Completer<int>();

  void _finish(int code) {
    unawaited(_out.close());
    unawaited(_err.close());
    _exit.complete(code);
  }

  @override
  late final IOSink stdin;
  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    _keyring.killed++;
    _finish(-1);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Writes half of the content, then fails as a full disk would.
class _InterruptedFile implements File {
  _InterruptedFile(this._file);
  final File _file;

  @override
  String get path => _file.path;

  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) {
    _file.writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2), flush: true);
    throw FileSystemException('disk full', path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
