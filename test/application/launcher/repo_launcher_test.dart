import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/launcher/process_runner.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/launcher/system_repo_launcher.dart';

class FakeProcessRunner implements ProcessRunner {
  FakeProcessRunner({
    this.probes = const {},
    this.failingExecutables = const {},
  });
  final Map<String, ProcessProbeResult> probes;
  final List<(String exe, List<String> args)> calls = [];
  final List<({String? workingDirectory, bool console})> options = [];
  final Set<String> failingExecutables;

  @override
  Future<ProcessProbeResult> probe(String command) async =>
      probes[command] ?? const ProcessProbeResult(false, null);

  @override
  Future<bool> startDetached(
    String executable,
    List<String> args, {
    String? workingDirectory,
    bool console = false,
  }) async {
    calls.add((executable, args));
    options.add((workingDirectory: workingDirectory, console: console));
    return !failingExecutables.contains(executable);
  }
}

class CountingRunner implements ProcessRunner {
  int probeCount = 0;
  @override
  Future<ProcessProbeResult> probe(String command) async {
    probeCount++;
    return const ProcessProbeResult(false, null);
  }

  @override
  Future<bool> startDetached(
    String executable,
    List<String> args, {
    String? workingDirectory,
    bool console = false,
  }) async => true;
}

RepoLocation _repo(String path) =>
    RepoLocation(const RepoId('id'), path, 'repo');

void main() {
  group('EditorTarget', () {
    test('equality is by id', () {
      const a = EditorTarget(
          id: 'vscode', displayName: 'VS Code', executable: 'code');
      const b = EditorTarget(
          id: 'vscode',
          displayName: 'VS Code',
          executable: '/usr/local/bin/code');
      expect(a, equals(b));
    });

    test('toString shows displayName', () {
      const e = EditorTarget(
          id: 'cursor', displayName: 'Cursor', executable: 'cursor');
      expect(e.toString(), contains('Cursor'));
    });
  });

  group('SystemRepoLauncher.revealInFiles', () {
    test('uses platform-correct command (windows)', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      await launcher.revealInFiles(_repo(r'C:\repo'));
      expect(fake.calls.single.$1, 'explorer.exe');
      // The folder is the working directory: explorer splits an argument on
      // commas, and opens Documents when the folder is gone.
      expect(fake.calls.single.$2, ['.']);
      expect(fake.options.single.workingDirectory, r'C:\repo');
    });

    test('throws LauncherException when spawn fails', () async {
      final fake = FakeProcessRunner(failingExecutables: {'explorer.exe'});
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      expect(
        () => launcher.revealInFiles(_repo(r'C:\repo')),
        throwsA(isA<LauncherException>()),
      );
    });

    test('macOS uses open', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'macos');
      await launcher.revealInFiles(_repo('/repo'));
      expect(fake.calls.single.$1, 'open');
    });

    test('linux uses xdg-open', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'linux');
      await launcher.revealInFiles(_repo('/repo'));
      expect(fake.calls.single.$1, 'xdg-open');
    });
  });

  group('SystemRepoLauncher.openInTerminal', () {
    // The folder never appears among the arguments: wt splits them on `;`.
    test('windows prefers wt.exe', () async {
      final fake = FakeProcessRunner(probes: {
        'wt.exe': const ProcessProbeResult(true, r'C:\apps\wt.exe'),
      });
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      await launcher.openInTerminal(_repo(r'C:\repo'));
      expect(fake.calls.single.$1, r'C:\apps\wt.exe');
      expect(fake.calls.single.$2, ['-d', '.']);
      expect(
        fake.options.single,
        (workingDirectory: r'C:\repo', console: false),
      );
    });

    test('windows falls back to powershell when wt.exe fails', () async {
      final fake = FakeProcessRunner(
        probes: {
          'wt.exe': const ProcessProbeResult(true, null),
          'powershell.exe': const ProcessProbeResult(true, null),
        },
        failingExecutables: {'wt.exe'},
      );
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      await launcher.openInTerminal(_repo(r'C:\repo'));
      expect(fake.calls.length, 2);
      expect(fake.calls.last.$1, 'powershell.exe');
      expect(fake.options.last, (workingDirectory: r'C:\repo', console: true));
    });

    test('windows falls back to cmd when wt and powershell fail', () async {
      final fake = FakeProcessRunner(
        probes: {
          'wt.exe': const ProcessProbeResult(true, null),
          'powershell.exe': const ProcessProbeResult(true, null),
          'cmd.exe': const ProcessProbeResult(true, null),
        },
        failingExecutables: {'wt.exe', 'powershell.exe'},
      );
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      await launcher.openInTerminal(_repo(r'C:\repo'));
      expect(fake.calls.last.$1, 'cmd.exe');
      expect(fake.options.last, (workingDirectory: r'C:\repo', console: true));
    });

    test('throws when all fallbacks fail', () async {
      final fake = FakeProcessRunner(
        probes: {
          'wt.exe': const ProcessProbeResult(true, null),
          'pwsh.exe': const ProcessProbeResult(true, null),
          'powershell.exe': const ProcessProbeResult(true, null),
          'cmd.exe': const ProcessProbeResult(true, null),
        },
        failingExecutables: {
          'wt.exe',
          'pwsh.exe',
          'powershell.exe',
          'cmd.exe',
        },
      );
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      expect(
        () => launcher.openInTerminal(_repo(r'C:\repo')),
        throwsA(isA<LauncherException>()),
      );
    });

    test('macos uses open -a Terminal', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'macos');
      await launcher.openInTerminal(_repo('/repo'));
      expect(fake.calls.single.$1, 'open');
      expect(fake.calls.single.$2, ['-a', 'Terminal', '/repo']);
    });

    test('linux tries gnome-terminal first', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'linux');
      await launcher.openInTerminal(_repo('/repo'));
      expect(fake.calls.single.$1, 'gnome-terminal');
    });

    test('linux xterm gets the folder without a shell line', () async {
      final fake = FakeProcessRunner(
        failingExecutables: {'gnome-terminal', 'konsole'},
      );
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'linux');
      await launcher.openInTerminal(_repo(r'/tmp/$(calc)'));
      expect(fake.calls.last.$1, 'xterm');
      expect(fake.calls.last.$2, isEmpty);
      expect(fake.options.last.workingDirectory, r'/tmp/$(calc)');
    });
  });

  group('SystemRepoLauncher.detectAvailableEditors', () {
    test('returns VS Code when `code` probe succeeds', () async {
      final fake = FakeProcessRunner(probes: {
        'code': const ProcessProbeResult(
            true, r'C:\Program Files\Microsoft VS Code\bin\code.cmd'),
      });
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      final editors = await launcher.detectAvailableEditors();
      expect(editors, hasLength(1));
      expect(editors.single.id, 'vscode');
      expect(editors.single.executable, contains('code'));
    });

    test('returns multiple editors when several probes succeed', () async {
      final fake = FakeProcessRunner(probes: {
        'code': const ProcessProbeResult(true, 'code'),
        'cursor': const ProcessProbeResult(true, 'cursor'),
        'rider64': const ProcessProbeResult(true, 'rider64'),
      });
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      final editors = await launcher.detectAvailableEditors();
      final ids = editors.map((e) => e.id).toSet();
      expect(ids, containsAll(['vscode', 'cursor', 'rider']));
    });

    test('returns empty list when no editor detected', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'linux');
      expect(await launcher.detectAvailableEditors(), isEmpty);
    });

    test('result is cached across calls', () async {
      final counting = CountingRunner();
      final launcher =
          SystemRepoLauncher(runner: counting, platformOverride: 'linux');
      await launcher.detectAvailableEditors();
      final firstCount = counting.probeCount;
      await launcher.detectAvailableEditors();
      expect(counting.probeCount, firstCount,
          reason: 'second call must not re-probe');
    });
  });

  group('SystemRepoLauncher.openInEditor', () {
    test('starts editor executable with repo path', () async {
      final fake = FakeProcessRunner();
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'windows');
      const editor = EditorTarget(
          id: 'vscode', displayName: 'VS Code', executable: 'code');
      await launcher.openInEditor(_repo(r'C:\repo'), editor);
      expect(fake.calls.single.$1, 'code');
      expect(fake.calls.single.$2, [r'C:\repo']);
    });

    test('throws LauncherException when spawn fails', () async {
      final fake = FakeProcessRunner(failingExecutables: {'code'});
      final launcher =
          SystemRepoLauncher(runner: fake, platformOverride: 'macos');
      const editor = EditorTarget(
          id: 'vscode', displayName: 'VS Code', executable: 'code');
      expect(
        () => launcher.openInEditor(_repo('/repo'), editor),
        throwsA(isA<LauncherException>()
            .having((e) => e.message, 'message', contains('VS Code'))),
      );
    });
  });
}
