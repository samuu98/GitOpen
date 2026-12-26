import 'package:path/path.dart' as p;

import 'preview_repo.dart';

/// Three branches on each other over the repository of the previews, with
/// `main` gone on since: the wind rose, its alerts, and the export of both.
/// They were pushed as they are to a server in the next folder. Asked for a
/// clash, the alerts do not go on top of `main` without a conflict.
extension StackRepo on PreviewRepo {
  static const names = [PreviewRepo.wind, 'feature/alerts', 'feature/export'];

  static PreviewRepo create({bool clash = false}) {
    final repo = PreviewRepo.create(clash: false);
    const files = {
      'feature/alerts': ('Warn when the wind picks up', 'src/alerts.ts'),
      'feature/export': ('Export the readings as a table', 'src/export.ts'),
    };
    var parent = PreviewRepo.wind;
    repo.standOn(PreviewRepo.wind, 'main', repo.sha('v2.4.0'));
    for (final MapEntry(key: name, value: (message, file)) in files.entries) {
      repo
        ..git(['switch', '-q', '-c', name, parent])
        ..commit('Niccolò Bassi', message, {
          file: 'export const what = "$message";\n',
          if (clash && name == 'feature/alerts')
            'src/sunrise.ts': 'export const what = "alerts";\n',
        })
        ..standOn(name, parent, repo.sha(parent));
      parent = name;
    }
    final server = p.join(p.dirname(repo.path), 'server.git');
    repo
      ..git(['init', '-q', '--bare', server])
      ..git(['config', 'remote.origin.url', server])
      ..git(['switch', '-q', 'feature/alerts']);
    for (final name in ['main', ...names]) {
      final ref = 'refs/heads/$name';
      repo.git(['--git-dir=$server', 'fetch', '-q', repo.path, '$ref:$ref']);
    }
    return repo
      ..git(['fetch', '-q', 'origin'])
      ..git(['branch', '-q', '--set-upstream-to=origin/main', 'main']);
  }

  void standOn(String branch, String parent, String base) => this
    ..git(['config', 'branch.$branch.gitopen-parent', parent])
    ..git(['config', 'branch.$branch.gitopen-base', base]);

  String onServer(String branch) => git([
    '--git-dir=${p.join(p.dirname(path), 'server.git')}',
    'rev-parse',
    branch,
  ]);

  List<String> subjects(String range) =>
      git(['log', '--reverse', '--format=%s', range]).split('\n');
}
