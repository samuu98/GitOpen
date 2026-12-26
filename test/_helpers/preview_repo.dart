import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A weather station with a branch to bring into another: `main` and
/// `feature/wind-rose`, three commits long, part at "Release 2.4.0". To join
/// them is clean, but the first commit of the branch alone clashes with `main`
/// over `src/units.ts`, unless [create] is told otherwise.
class PreviewRepo {
  PreviewRepo._(this._root) : path = p.join(_root.path, 'meridian');

  final Directory _root;
  final String path;
  double _hoursAgo = 24 * 14;

  static const wind = 'feature/wind-rose';
  static const first = 'Add the wind sensor to the station model';
  static const last = 'Draw the wind rose from hourly averages';

  static PreviewRepo create({bool clash = true}) {
    final repo = PreviewRepo._(
      Directory.systemTemp.createTempSync('gitopen_demo'),
    );
    Directory(repo.path).createSync();
    repo
      ..git(['init', '-q', '-b', 'main'])
      ..git(['config', 'user.name', 'Niccolò Bassi'])
      ..git(['config', 'user.email', 'niccolo@meridian.dev'])
      ..git(['config', 'core.autocrlf', 'false']);
    for (final (who, message, file) in [
      ('Kaia Holm', 'Start the dashboard', 'README.md'),
      ('Tomás Vidal', 'Load the map tiles after the readings', 'src/map.ts'),
      ('Ines Moreau', 'Move unit labels next to the values', 'src/labels.ts'),
      ('Tomás Vidal', 'Update the station list', 'src/stations.ts'),
      ('Kaia Holm', 'Round pressure to one decimal', 'src/pressure.ts'),
      ('Yuki Sato', 'Store readings in IndexedDB', 'src/store.ts'),
      ('Yuki Sato', 'Keep readings when the network drops', 'src/offline.ts'),
      ('Tomás Vidal', 'Speed up the map when zoomed out', 'src/map.ts'),
      ('Kaia Holm', 'Release 2.4.0', 'src/units.ts'),
    ]) {
      repo.commit(who, message, {file: _source(file, message)});
    }
    repo
      ..git(['tag', 'v2.4.0'])
      ..git(['checkout', '-q', '-b', wind])
      ..commit('Niccolò Bassi', first, {
        'src/station.ts': _source('src/station.ts', first),
        if (clash) 'src/units.ts': _units('kn'),
      })
      ..git(['checkout', '-q', 'main'])
      ..commit('Ines Moreau', 'Read sunrise in the station’s time zone', {
        'src/sunrise.ts': _source('src/sunrise.ts', 'zone'),
      })
      ..commit('Tomás Vidal', 'Show the wind in km/h', {
        'src/units.ts': _units('km/h'),
      })
      ..git(['checkout', '-q', wind])
      ..commit('Niccolò Bassi', 'Group wind samples by sector', {
        'src/sectors.ts': _source('src/sectors.ts', 'sector'),
        if (clash) 'src/units.ts': _units('m/s'),
      })
      ..commit('Niccolò Bassi', last, {
        'src/rose.ts': _source('src/rose.ts', 'rose'),
      })
      ..git(['checkout', '-q', 'main'])
      ..git(['config', 'remote.origin.url', 'https://git.meridian.dev/app'])
      ..git([
        'config',
        'remote.origin.fetch',
        '+refs/heads/*:refs/remotes/origin/*',
      ])
      ..git(['update-ref', 'refs/remotes/origin/main', 'main'])
      ..git(['branch', '-q', '--set-upstream-to=origin/main', 'main']);
    return repo;
  }

  static String _source(String file, String what) => file == 'src/units.ts'
      ? _units('m/s')
      : '// $file\nexport const what = "$what";\n';

  static String _units(String wind) =>
      'export const units = {\n  pressure: "hPa",\n  wind: "$wind",\n};\n';

  String git(List<String> args) {
    final when = DateTime.now().subtract(
      Duration(minutes: (_hoursAgo * 60).round()),
    );
    final stamp = '${when.millisecondsSinceEpoch ~/ 1000} +0000';
    final result = Process.runSync(
      'git',
      args,
      workingDirectory: path,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
      environment: {
        'GIT_CONFIG_GLOBAL': Platform.isWindows ? 'NUL' : '/dev/null',
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_AUTHOR_DATE': stamp,
        'GIT_COMMITTER_DATE': stamp,
      },
    );
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(' ')}: ${result.stderr}');
    }
    return (result.stdout as String).trim();
  }

  void commit(String who, String message, Map<String, String> files) {
    _hoursAgo *= 0.7;
    for (final MapEntry(key: file, value: content) in files.entries) {
      File(p.join(path, file))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(content);
    }
    final name = who.split(' ').first.toLowerCase().replaceAll('ò', 'o');
    git(['add', '-A']);
    git(['commit', '-q', '-m', message, '--author=$who <$name@meridian.dev>']);
  }

  String sha(String ref) => git(['rev-parse', ref]);

  /// Everything a preview must leave alone.
  String get state => [
    git(['for-each-ref']),
    git(['symbolic-ref', '-q', 'HEAD']),
    git(['status', '--porcelain=v2', '--branch', '-uall']),
    git(['count-objects', '-v']),
    git(['stash', 'list']),
  ].join('\n');

  void delete() {
    for (var tries = 0; _root.existsSync() && tries < 20; tries++) {
      try {
        _root.deleteSync(recursive: true);
      } on FileSystemException {
        sleep(const Duration(milliseconds: 100));
      }
    }
  }
}
