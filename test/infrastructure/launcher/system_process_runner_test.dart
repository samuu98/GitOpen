import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/launcher/process_runner.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/launcher/system_process_runner.dart';
import 'package:gitopen/infrastructure/launcher/system_repo_launcher.dart';
import 'package:path/path.dart' as p;

/// Records its working directory and its arguments next to itself, one per
/// line. A window-less executable, so the tests never flash a console.
const _writerSource = r'''
using System; using System.IO; using System.Text;
class W { static void Main(string[] a) {
  string dir = AppDomain.CurrentDomain.BaseDirectory;
  string text = Environment.CurrentDirectory + "\n" + string.Join("\n", a);
  File.WriteAllText(Path.Combine(dir, "out.tmp"), text, new UTF8Encoding(false));
  File.Move(Path.Combine(dir, "out.tmp"), Path.Combine(dir, "out.txt"));
} }
''';

const _names = [
  'a&calc',
  'R&D',
  '100% (x86)',
  'a^b!',
  "it's",
  'with some spaces',
  'perché così',
  '日本語 проект',
  '%PATH%',
  'a;b,c=d',
];

/// Runs every program through the real runner, but as the argument writer.
class _RedirectingRunner implements ProcessRunner {
  _RedirectingRunner(this.writer);
  final String writer;
  final _real = SystemProcessRunner();

  @override
  Future<ProcessProbeResult> probe(String command) async =>
      command == probeFor
      ? ProcessProbeResult(true, writer)
      : const ProcessProbeResult(false, null);

  String probeFor = 'wt.exe';

  @override
  Future<bool> startDetached(
    String executable,
    List<String> args, {
    String? workingDirectory,
    bool console = false,
  }) => _real.startDetached(
    writer,
    args,
    workingDirectory: workingDirectory,
    console: console,
  );
}

RepoLocation _repo(String path) =>
    RepoLocation(const RepoId('id'), path, 'repo');

EditorTarget _editor(String executable) =>
    EditorTarget(id: 'e', displayName: 'My Editor', executable: executable);

void main() {
  late Directory root;
  late Directory tools;

  setUpAll(() async {
    final temp = await Directory.systemTemp.createTemp('gitopen_launch_');
    // Without the 8.3 short name of the user folder.
    root = Directory(await temp.resolveSymbolicLinks());
    // The editor itself lives in a folder that needs quoting.
    tools = await Directory(p.join(root.path, 'My Editor & co')).create();
    if (Platform.isWindows) {
      final source = File(p.join(root.path, 'w.cs'));
      await source.writeAsString(_writerSource);
      final result = await Process.run(
        r'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe',
        ['/nologo', '/target:winexe', '/out:w.exe', 'w.cs'],
        workingDirectory: root.path,
      );
      expect(result.exitCode, 0, reason: '${result.stdout}');
      await File(p.join(root.path, 'w.exe')).copy(p.join(tools.path, 'e.exe'));
      await File(
        p.join(tools.path, 'shim.cmd'),
      ).writeAsString('@echo off\r\n"%~dp0e.exe" %*\r\n');
      await File(
        p.join(tools.path, 'broken.cmd'),
      ).writeAsString('@exit /b 3\r\n');
      await File(
        p.join(tools.path, 'slow.cmd'),
      ).writeAsString('@ping -n 3 127.0.0.1 >nul\r\n@exit /b 3\r\n');
    } else {
      final script = File(p.join(tools.path, 'e'));
      await script.writeAsString(
        '#!/bin/sh\n'
        r'd=$(dirname "$0")'
        '\n'
        r'{ pwd; printf "%s\n" "$@"; } > "$d/out.tmp"'
        '\n'
        r'mv "$d/out.tmp" "$d/out.txt"'
        '\n',
      );
      final broken = File(p.join(tools.path, 'broken'));
      await broken.writeAsString('#!/bin/sh\nexit 3\n');
      await Process.run('chmod', ['+x', script.path, broken.path]);
    }
  });

  tearDownAll(() async {
    for (var i = 0; i < 20 && root.existsSync(); i++) {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  });

  /// What the writer saw: its working directory, then its arguments.
  Future<List<String>> written() async {
    final out = File(p.join(tools.path, 'out.txt'));
    for (var i = 0; i < 100 && !out.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final lines = const LineSplitter().convert(await out.readAsString());
    await out.delete();
    return lines;
  }

  Future<Directory> folder(String name) =>
      Directory(p.join(root.path, name)).create();

  group('Windows', () {
    for (final name in _names) {
      test('every tool gets the folder "$name" untouched', () async {
        final dir = (await folder(name)).path;
        final launcher = SystemRepoLauncher();
        for (final editor in ['e.exe', 'shim.cmd']) {
          final executable = p.join(tools.path, editor);
          await launcher.openInEditor(_repo(dir), _editor(executable));
          expect((await written()).skip(1), [dir], reason: editor);
          final file = p.join(dir, 'f & g.txt');
          await launcher.openFileInEditor(executable, file);
          expect((await written()).skip(1), [file], reason: editor);
        }

        final redirect = _RedirectingRunner(p.join(tools.path, 'e.exe'));
        final redirected = SystemRepoLauncher(runner: redirect);
        await redirected.revealInFiles(_repo(dir));
        expect(await written(), [dir, '.']);
        await redirected.openInTerminal(_repo(dir));
        expect(await written(), [dir, '-d', '.']);
        redirect.probeFor = 'powershell.exe';
        await redirected.openInTerminal(_repo(dir));
        expect(await written(), [dir, '-NoExit']);
      });
    }

    test('a drive root survives the quoting of a shim', () async {
      await SystemRepoLauncher().openInEditor(
        _repo(r'C:\'),
        _editor(p.join(tools.path, 'shim.cmd')),
      );
      expect((await written()).skip(1), [r'C:\']);
    });

    test('an editor configured without extension finds its shim', () async {
      final dir = await folder('no & extension');
      // The Unix script beside it, as VS Code ships it, cannot be started.
      await File(p.join(dir.path, 'edit')).writeAsString('#!/bin/sh');
      await File(p.join(dir.path, 'edit.cmd')).writeAsString(
        '@"${p.join(tools.path, 'e.exe')}" %*\r\n',
      );
      await SystemRepoLauncher().openInEditor(
        _repo(dir.path),
        _editor(p.join(dir.path, 'edit')),
      );
      expect((await written()).skip(1), [dir.path]);
    });

    test('probe finds the program, not the Unix script', () async {
      final found = await SystemProcessRunner().probe('cmd');
      expect(found.resolvedPath!.toLowerCase(), endsWith(r'\cmd.exe'));
      final injected = await SystemProcessRunner().probe(r'x&echo C:\y.exe');
      expect(injected.found, isFalse);
    });

    test('a shim still running after the wait counts as started', () async {
      final runner = SystemProcessRunner(
        earlyExit: const Duration(milliseconds: 300),
      );
      expect(
        await runner.startDetached(p.join(tools.path, 'slow.cmd'), const []),
        isTrue,
      );
    });
  }, skip: !Platform.isWindows);

  group('Linux', () {
    for (final name in [..._names, r'$(touch x)', '`id`']) {
      test('every tool gets the folder "$name" untouched', () async {
        final dir = (await folder(name)).path;
        final executable = p.join(tools.path, 'e');
        final launcher = SystemRepoLauncher(
          runner: _RedirectingRunner(executable),
          platformOverride: 'linux',
        );
        await launcher.openInEditor(_repo(dir), _editor(executable));
        expect((await written()).skip(1), [dir]);
        await launcher.revealInFiles(_repo(dir));
        expect((await written()).skip(1), [dir]);
        await launcher.openInTerminal(_repo(dir));
        expect((await written()).skip(1), ['--working-directory=$dir']);
      });
    }
  }, skip: !Platform.isLinux);

  test('a launch that fails says so', () async {
    final launcher = SystemRepoLauncher();
    final broken = Platform.isWindows ? 'broken.cmd' : 'broken';
    for (final name in [broken, 'missing.exe', 'missing.cmd']) {
      await expectLater(
        launcher.openInEditor(
          _repo(root.path),
          _editor(p.join(tools.path, name)),
        ),
        throwsA(
          isA<LauncherException>().having(
            (e) => e.message,
            'message',
            contains('My Editor'),
          ),
        ),
        reason: name,
      );
    }
    await expectLater(
      launcher.revealInFiles(_repo(p.join(root.path, 'gone'))),
      throwsA(isA<LauncherException>()),
    );
  });
}
