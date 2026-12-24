import 'dart:io';

import 'package:gitopen/application/launcher/process_runner.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/launcher/system_process_runner.dart';

// Platform values: 'windows' | 'macos' | 'linux'.
class SystemRepoLauncher implements RepoLauncher {

  SystemRepoLauncher({
    ProcessRunner? runner,
    String? platformOverride,
  })  : _runner = runner ?? SystemProcessRunner(),
        _platform = platformOverride ?? _detectPlatform();
  final ProcessRunner _runner;
  final String _platform;

  static String _detectPlatform() {
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    return 'linux';
  }

  @override
  Future<void> revealInFiles(RepoLocation repo) async {
    // As its working directory, explorer cannot misread the folder: it splits
    // an argument on commas and opens Documents for a folder that is gone.
    final (exe, args, cwd) = switch (_platform) {
      'windows' => ('explorer.exe', ['.'], repo.path),
      'macos' => ('open', [repo.path], null),
      _ => ('xdg-open', [repo.path], null),
    };
    final ok = await _runner.startDetached(exe, args, workingDirectory: cwd);
    if (!ok) {
      throw LauncherException('Could not open file manager ($exe).');
    }
  }

  @override
  Future<void> openInTerminal(RepoLocation repo) async {
    if (_platform == 'windows') {
      // The folder is always the working directory, never an argument: wt
      // splits its arguments on `;` and would run what follows.
      const candidates = <(String, List<String>, {bool console})>[
        ('wt.exe', ['-d', '.'], console: false),
        ('pwsh.exe', ['-NoExit'], console: true),
        ('powershell.exe', ['-NoExit'], console: true),
        ('cmd.exe', ['/K'], console: true),
      ];
      for (final (exe, args, :console) in candidates) {
        final probed = await _runner.probe(exe);
        if (!probed.found) continue;
        final ok = await _runner.startDetached(
          probed.resolvedPath ?? exe,
          args,
          workingDirectory: repo.path,
          console: console,
        );
        if (ok) return;
      }
      throw const LauncherException(
        'No terminal application available. Install Windows Terminal or '
        'ensure powershell/cmd is on PATH.',
      );
    }
    final chain = _terminalChain(repo.path);
    for (final (exe, args) in chain) {
      final ok = await _runner.startDetached(
        exe,
        args,
        workingDirectory: repo.path,
      );
      if (ok) return;
    }
    throw const LauncherException(
      'No terminal application available. Install gnome-terminal, konsole, '
      'or ensure your default terminal is on PATH.',
    );
  }

  List<(String, List<String>)> _terminalChain(String path) {
    switch (_platform) {
      case 'macos':
        return [
          ('open', ['-a', 'Terminal', path]),
        ];
      default:
        return [
          ('gnome-terminal', ['--working-directory=$path']),
          ('konsole', ['--workdir', path]),
          // xterm starts in its working directory, which is the folder.
          ('xterm', const []),
        ];
    }
  }

  @override
  Future<void> openInEditor(RepoLocation repo, EditorTarget editor) async {
    final ok = await _runner.startDetached(editor.executable, [repo.path]);
    if (!ok) {
      throw LauncherException('Could not open ${editor.displayName}.');
    }
  }

  @override
  Future<void> openFileInEditor(
    String editorExecutable,
    String absolutePath,
  ) async {
    final ok = await _runner.startDetached(editorExecutable, [absolutePath]);
    if (!ok) {
      throw LauncherException('Could not open $editorExecutable.');
    }
  }

  List<EditorTarget>? _editorCache;

  static const List<
          ({String id, String displayName, List<String> commands})>
      _editorProbeTable = [
    (id: 'vscode', displayName: 'VS Code', commands: ['code', 'code.cmd']),
    (id: 'cursor', displayName: 'Cursor', commands: ['cursor', 'cursor.cmd']),
    (id: 'idea', displayName: 'IntelliJ IDEA', commands: ['idea64', 'idea']),
    (
      id: 'webstorm',
      displayName: 'WebStorm',
      commands: ['webstorm64', 'webstorm'],
    ),
    (id: 'rider', displayName: 'Rider', commands: ['rider64', 'rider']),
    (id: 'sublime', displayName: 'Sublime Text', commands: ['subl']),
    (
      id: 'studio',
      displayName: 'Android Studio',
      commands: ['studio64', 'studio'],
    ),
    (id: 'fleet', displayName: 'Fleet', commands: ['fleet']),
  ];

  @override
  Future<List<EditorTarget>> detectAvailableEditors() async {
    if (_editorCache != null) return _editorCache!;
    final found = <EditorTarget>[];
    for (final entry in _editorProbeTable) {
      for (final cmd in entry.commands) {
        final result = await _runner.probe(cmd);
        if (result.found) {
          found.add(EditorTarget(
            id: entry.id,
            displayName: entry.displayName,
            executable: result.resolvedPath ?? cmd,
          ));
          break;
        }
      }
    }
    _editorCache = List.unmodifiable(found);
    return _editorCache!;
  }
}
