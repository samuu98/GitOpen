import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/launcher/process_runner.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

final _bytes = utf8.encode('the package');

ReleaseAsset _asset({
  String name = 'gitopen_9.9.9_amd64.deb',
  int? size,
  String? digest,
}) => ReleaseAsset(
  name: name,
  downloadUrl: 'https://example.com/file',
  sizeBytes: size ?? _bytes.length,
  sha256: digest ?? sha256.convert(_bytes).toString(),
);

class _FakeLauncher implements ProcessRunner {
  _FakeLauncher({this.opens = true});
  final bool opens;
  final started = <(String, List<String>)>[];

  @override
  Future<ProcessProbeResult> probe(String command) async =>
      const ProcessProbeResult(false, null);

  @override
  Future<bool> startDetached(
    String executable,
    List<String> args, {
    String? workingDirectory,
    bool console = false,
  }) async {
    started.add((executable, args));
    return opens;
  }
}

void main() {
  /// Every package handed to the package manager: its path and content.
  late List<(String, String)> installed;
  late _FakeLauncher launcher;

  /// Stands in for the system temporary folder.
  late Directory temp;

  setUp(() async {
    installed = [];
    launcher = _FakeLauncher();
    final dir = await Directory.systemTemp.createTemp('gitopen_install_');
    temp = Directory(await dir.resolveSymbolicLinks());
  });

  tearDown(() async {
    // The helper leaves the folder a moment after its last visible step.
    await _until(() {
      try {
        temp.deleteSync(recursive: true);
      } on FileSystemException {
        return false;
      }
      return true;
    });
  });

  Future<void> install(
    GitHubReleaseUpdater updater,
    ReleaseAsset asset, {
    void Function(UpdatePhase)? onPhase,
  }) => IOOverrides.runZoned(
    () => updater.downloadAndInstall(asset, onPhase: onPhase),
    getSystemTempDirectory: () => temp,
  );

  List<String> leftovers() => [
    for (final entry in temp.listSync())
      if (entry is Directory) p.basename(entry.path),
  ];

  GitHubReleaseUpdater linux({
    int exitCode = 0,
    bool pkexec = true,
    List<int>? served,
  }) => GitHubReleaseUpdater(
    client: MockClient((_) async => http.Response.bytes(served ?? _bytes, 200)),
    platform: InstallerPlatform.linux,
    launcher: launcher,
    appPid: 4321,
    appExecutable: '/opt/gitopen/gitopen',
    run: (executable, args) async {
      if (!pkexec) throw ProcessException(executable, args);
      final file = File(args.last);
      installed.add((file.path, await file.readAsString()));
      return ProcessResult(1, exitCode, '', '');
    },
  );

  Matcher refused(String text) => throwsA(
    isA<UpdateInstallException>().having(
      (e) => e.message,
      'message',
      contains(text),
    ),
  );

  group('verification', () {
    test('a matching file is installed from a fresh private folder', () async {
      final phases = <UpdatePhase>[];
      final updater = linux();
      await install(updater, _asset(), onPhase: phases.add);
      await install(updater, _asset());
      expect(phases, [UpdatePhase.verifying, UpdatePhase.installing]);
      expect(installed.map((i) => i.$2), ['the package', 'the package']);
      final folders = installed.map((i) => p.dirname(i.$1)).toSet();
      expect(folders, hasLength(2));
      expect(folders.map(p.dirname).toSet(), {temp.path});
      expect(leftovers(), isEmpty);
    });

    test('a wrong checksum or size is never installed', () async {
      final updater = linux();
      await expectLater(
        install(updater, _asset(digest: '0' * 64)),
        refused('does not match the checksum'),
      );
      await expectLater(
        install(updater, _asset(size: _bytes.length + 1)),
        refused('not the size'),
      );
      await expectLater(
        install(updater, _asset(size: _bytes.length - 1)),
        refused('not the size'),
      );
      expect(installed, isEmpty);
      expect(leftovers(), isEmpty);
    });

    test('nothing is downloaded without a published digest', () async {
      var requests = 0;
      final updater = GitHubReleaseUpdater(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(_bytes, 200);
        }),
        platform: InstallerPlatform.linux,
      );
      await expectLater(
        install(
          updater,
          ReleaseAsset(
            name: 'a.deb',
            downloadUrl: 'https://example.com/a',
            sizeBytes: _bytes.length,
          ),
        ),
        refused('release page'),
      );
      expect(requests, 0);
    });
  });

  group('Linux', () {
    test('relaunches after a successful install', () async {
      await install(linux(), _asset());
      expect(launcher.started.single.$1, 'sh');
      expect(
        launcher.started.single.$2.last,
        linuxRelaunchScript(4321, '/opt/gitopen/gitopen'),
      );
    });

    test('a cancelled authorization keeps the app open and says so', () async {
      await expectLater(
        install(linux(exitCode: 126), _asset()),
        refused('cancelled'),
      );
      expect(launcher.started, isEmpty);
    });

    test('a failed install opens the system installer', () async {
      await expectLater(
        install(linux(exitCode: 100), _asset()),
        refused('opened in the system installer'),
      );
      final (executable, args) = launcher.started.single;
      expect(executable, 'xdg-open');
      expect(File(args.single).existsSync(), isTrue);
    });

    test('without a package handler it gives the path and command', () async {
      launcher = _FakeLauncher(opens: false);
      late String message;
      try {
        await install(linux(pkexec: false), _asset());
      } on UpdateInstallException catch (e) {
        message = e.message;
      }
      final path = launcher.started.single.$2.single;
      expect(message, contains('The package is $path'));
      expect(message, contains("sudo apt install '$path'"));
      expect(await File(path).readAsString(), 'the package');
    });
  });

  group('Windows helper', () {
    /// Compiles a window-less program that records its start in [log], then
    /// exits with [code].
    Future<File> program(String name, {int code = 0}) async {
      final source = File(p.join(temp.path, '$name.cs'));
      final log = p.join(temp.path, '$name.log').replaceAll(r'\', '/');
      await source.writeAsString(
        'class P { static int Main(string[] a) { '
        'System.IO.File.WriteAllText("$log", string.Join(" ", a)); '
        'return $code; } }',
      );
      final result = await Process.run(
        r'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe',
        ['/nologo', '/target:winexe', '/out:$name.exe', '$name.cs'],
        workingDirectory: temp.path,
      );
      expect(result.exitCode, 0, reason: '${result.stdout}');
      return File(p.join(temp.path, '$name.exe'));
    }

    Future<bool> appears(File file) async {
      for (var i = 0; i < 100; i++) {
        if (file.existsSync()) return true;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return false;
    }

    for (final code in [0, 5]) {
      test('an installer that exits with $code', () async {
        final setup = await (await program('setup', code: code)).readAsBytes();
        final app = await program('app');
        // Stands in for the running GitOpen.
        final running = await Process.start('ping', ['-n', '60', '127.0.0.1']);
        addTearDown(running.kill);
        unawaited(running.stdout.drain<void>());
        final failure = p.join(temp.path, 'failed.txt');
        final updater = GitHubReleaseUpdater(
          client: MockClient((_) async => http.Response.bytes(setup, 200)),
          platform: InstallerPlatform.windows,
          failurePath: () async => failure,
          appPid: running.pid,
          appExecutable: app.path,
        );
        await install(
          updater,
          ReleaseAsset(
            name: 'GitOpen Setup & 9.exe',
            downloadUrl: 'https://example.com/setup',
            sizeBytes: setup.length,
            sha256: sha256.convert(setup).toString(),
          ),
        );
        final setupLog = File(p.join(temp.path, 'setup.log'));
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(setupLog.existsSync(), isFalse, reason: 'GitOpen still runs');

        running.kill();
        expect(await appears(setupLog), isTrue);
        final appLog = File(p.join(temp.path, 'app.log'));
        if (code == 0) {
          await _until(() => leftovers().isEmpty);
          expect(await updater.takeInstallFailure(), isNull);
          expect(appLog.existsSync(), isFalse, reason: 'the installer does it');
          expect(
            await setupLog.readAsString(),
            '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART',
          );
        } else {
          expect(await appears(appLog), isTrue);
          expect(await updater.takeInstallFailure(), contains('with code 5'));
          expect(await updater.takeInstallFailure(), isNull);
          await _until(() => leftovers().isEmpty);
        }
        expect(leftovers(), isEmpty);
      });
    }
  }, skip: !Platform.isWindows);
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
