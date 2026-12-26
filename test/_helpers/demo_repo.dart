import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A throwaway "meridian" git repository (a TypeScript weather-station
/// dashboard) with a fixed history, for screenshot galleries.
///
/// Authors, dates and content are fixed, only local/isolated git config is
/// used, and everything lives under one temp folder removed by [dispose].
class DemoRepo {
  DemoRepo._(this._root);

  final Directory _root;

  /// The folder of the repository, which gives it its name.
  String _name = 'meridian';

  late final Map<String, String> _env = {
    'GIT_CONFIG_GLOBAL': '${_root.path}/gitconfig',
    'GIT_CONFIG_NOSYSTEM': '1',
  };

  String get path => '${_root.path}/$_name';

  String get _origin => '${_root.path}/origin.git';

  /// With [conflicted] the working copy is instead left stopped in a merge
  /// with two conflicted files.
  static DemoRepo create({bool conflicted = false}) => _create((repo) {
    repo._build();
    conflicted ? repo._conflict() : repo._dirty();
  });

  /// The history, branches and stashes of the approved mockup, on top of
  /// enough older commits to reach its count.
  static DemoRepo asInTheMockup() => _create((repo) => repo._buildMockup());

  /// Stopped in the conflicts of the approved mockup: `main` merged into
  /// `feature/wind-rose`, or the same two changes put together [by] a rebase,
  /// a cherry-pick, a revert, a stash or a merge of two branches at once (an
  /// octopus). By `nothing`, they are still apart.
  static DemoRepo inConflict({String by = 'merge'}) => _create((repo) {
    repo
      .._startUnits()
      .._changeUnits();
    if (by == 'nothing') return;
    if (by == 'octopus') {
      repo
        .._switch('docs/units', from: 'v2.4.0')
        .._write('docs/units.md', 'Knots and km/h.\n')
        .._commitAll('Kofi Mensah', 4, 'Explain the units')
        .._switch('feature/wind-rose')
        ..git(['merge', 'docs/units', 'main']);
    } else if (by == 'stash') {
      repo
        .._edit('src/units.ts', 'GUST = 21', 'GUST = 25')
        ..git(['stash', '-q'])
        .._edit('src/units.ts', 'GUST = 21', 'GUST = 19')
        .._commitAll(_nora, 1, 'Lower the gusts')
        ..git(['stash', 'pop']);
    } else {
      repo.git([by, if (by == 'revert') '--no-edit', 'main']);
    }
  });

  /// Runs git in the repository, whether it succeeds or not.
  String git(List<String> args) => _git(args, allowFailure: true);

  /// Stopped in a merge of files without two texts to put together: an image
  /// both sides changed, a link, and a file one side deleted.
  static DemoRepo inConflictWithoutTexts() => _create((repo) {
    repo
      .._startUnits()
      .._changeOthers()
      .._git(['merge', 'main'], allowFailure: true);
  });

  static DemoRepo _create(void Function(DemoRepo repo) build) {
    final repo = DemoRepo._(
      Directory.systemTemp.createTempSync('gitopen_demo'),
    );
    try {
      File('${repo._root.path}/gitconfig').createSync();
      build(repo);
    } on Object {
      repo.dispose();
      rethrow;
    }
    return repo;
  }

  /// Points `origin` at github.com (nothing is fetched: the tracking refs
  /// from the local origin stay).
  void useGitHubOrigin() => _git([
    'remote',
    'set-url',
    'origin',
    'https://github.com/meridian-labs/meridian.git',
  ]);

  /// Leaves nothing to push or pull on the current branch.
  void pushEverything() =>
      _git(['push', '-q', '--force', '-u', 'origin', 'HEAD']);

  void detachHead() => _git(['switch', '-q', '--detach']);

  /// Goes on in a clone with this [name], on a new [branch].
  void continueAs({required String name, required String branch}) {
    _git(['clone', '-q', '.', '../$name']);
    _name = name;
    _switch(branch, from: 'develop');
  }

  /// From the merge a conflicted one is stopped in, to a rebase stopped at the
  /// first of three commits.
  void rebaseInstead() {
    _git(['merge', '--abort']);
    _commit('lu', 'Show the units of the gusts', ['docs/units.md']);
    _commit('lu', 'Explain the thresholds', ['docs/alerts.md']);
    _git(['rebase', 'feature/alert-tuning'], allowFailure: true);
  }

  void dispose() {
    if (!_root.existsSync()) return;
    // Git writes its objects read-only, which blocks deletion on Windows.
    if (Platform.isWindows) {
      Process.runSync('attrib', ['-R', '${_root.path}\\*', '/S', '/D']);
    }
    try {
      _root.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      stderr.writeln('demo repo not removed: $e');
    }
  }

  static const _authors = {
    'ada': ('Ada Ferreira', 'ada@meridian.dev'),
    'jon': ('Jonas Lindqvist', 'jonas@meridian.dev'),
    'mei': ('Mei Tanaka', 'mei@meridian.dev'),
    'sam': ('Samir Haddad', 'samir@meridian.dev'),
    'lu': ('Lucia Romano', 'lucia@meridian.dev'),
  };

  var _clock = DateTime.utc(2026, 11, 9, 8, 40);

  String _git(
    List<String> args, {
    Map<String, String> env = const {},
    String? dir,
    bool allowFailure = false,
  }) {
    final result = Process.runSync(
      'git',
      args,
      workingDirectory: dir ?? path,
      environment: {..._env, ...env},
    );
    if (result.exitCode != 0 && !allowFailure) {
      throw StateError('git ${args.join(' ')}: ${result.stderr}');
    }
    return '${result.stdout}';
  }

  /// Author/committer identity and date for the next history entry.
  Map<String, String> _stamp(String who) {
    _clock = _clock.add(const Duration(hours: 16, minutes: 7));
    final (name, email) = _authors[who]!;
    final date = _clock.toIso8601String();
    return {
      'GIT_AUTHOR_NAME': name,
      'GIT_AUTHOR_EMAIL': email,
      'GIT_AUTHOR_DATE': date,
      'GIT_COMMITTER_NAME': name,
      'GIT_COMMITTER_EMAIL': email,
      'GIT_COMMITTER_DATE': date,
    };
  }

  void _write(String file, String content) {
    File('$path/$file')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  void _append(String file, String line) {
    final target = File('$path/$file');
    final old = target.existsSync() ? target.readAsStringSync() : '';
    _write(file, '$old$line\n');
  }

  void _commit(String who, String message, List<String> files) {
    for (final file in files) {
      _append(file, _line(file, message));
    }
    _git(['add', '-A']);
    _git(['commit', '-q', '-m', message], env: _stamp(who));
  }

  /// What a commit adds to [file]: its own message, as a note or a comment.
  static String _line(String file, String message) {
    if (file.endsWith('.md')) return '- $message';
    if (file.endsWith('.css')) return '/* $message */';
    return '// $message';
  }

  void _switch(String branch, {String? from}) => _git([
    'switch',
    '-q',
    if (from != null) '-c',
    branch,
    ?from,
  ]);

  void _merge(String who, String branch, [String? message]) => _git([
    'merge',
    '-q',
    '--no-ff',
    '-m',
    message ?? "Merge branch '$branch' into ${_current()}",
    branch,
  ], env: _stamp(who));

  String _current() => _git(['branch', '--show-current']).trim();

  void _tag(String name) =>
      _git(['tag', '-a', name, '-m', 'Release $name'], env: _stamp('ada'));

  static String get _stationSource => [
    "import { Reading, Station } from '../types';",
    '',
    'export const STALE_AFTER_MINUTES = 15;',
    '',
    'export function latestReading(station: Station): Reading | undefined {',
    '  return station.readings.at(-1);',
    '}',
    '',
    for (final (name, unit) in [
      ('Temperature', 'celsius'),
      ('Humidity', 'percent'),
      ('Pressure', 'hectopascal'),
      ('WindSpeed', 'metresPerSecond'),
      ('Rainfall', 'millimetres'),
      ('Visibility', 'kilometres'),
    ]) ...[
      'export function format$name(value: number): string {',
      '  const rounded = Math.round(value * 10) / 10;',
      '  return `\${rounded} $unit`;',
      '}',
      '',
    ],
  ].join('\n');

  static const _refreshSource = '''
import { config } from '../config';

type Refresh = () => Promise<void>;

/** Coalesces bursts of refresh requests into one collector call. */
export function debounceRefresh(refresh: Refresh, waitMs = 400): () => void {
  let timer: number | undefined;
  return () => {
    window.clearTimeout(timer);
    timer = window.setTimeout(() => void refresh(), waitMs);
  };
}

export function scheduleRefresh(refresh: Refresh): number {
  const debounced = debounceRefresh(refresh);
  return window.setInterval(debounced, config.refreshSeconds * 1000);
}
''';

  /// Replaces the first [from] in [file].
  void _edit(String file, String from, String to) {
    final target = File('$path/$file');
    target.writeAsStringSync(target.readAsStringSync().replaceFirst(from, to));
  }

  void _build() {
    Directory(path).createSync();
    _git(['init', '-q', '-b', 'main']);
    for (final entry in {
      'user.name': 'Ada Ferreira',
      'user.email': 'ada@meridian.dev',
      'core.autocrlf': 'false',
      'commit.gpgsign': 'false',
      'tag.gpgsign': 'false',
    }.entries) {
      _git(['config', entry.key, entry.value]);
    }

    _write(
      'package.json',
      '{\n  "name": "meridian",\n  "version": "2.4.0"\n}\n',
    );
    _write('src/station/station.ts', _stationSource);
    _write(
      'src/config.ts',
      'export const config = {\n  refreshSeconds: 60,\n'
          "  units: 'metric',\n  timezone: 'UTC',\n};\n",
    );
    _write(
      'src/alerts/thresholds.ts',
      'export const thresholds = {\n  windGust: 17,\n  frost: 0,\n'
          '  heavyRain: 8,\n};\n',
    );
    _commit('ada', 'Scaffold the dashboard with Vite and TypeScript', [
      'README.md',
      'src/main.ts',
    ]);
    _commit('jon', 'Add station and reading types', ['src/types.ts']);
    _commit('mei', 'Lay out the dashboard grid', ['src/ui/grid.css']);
    _commit('sam', 'Fetch readings from the collector API', [
      'src/api/client.ts',
    ]);
    _commit('lu', 'Render the temperature tile', ['src/ui/tiles.ts']);
    _commit('ada', 'Retry collector requests with backoff', [
      'src/api/retry.ts',
    ]);
    for (final (who, message, file) in [
      ('jon', 'Configure ESLint and Prettier', 'docs/tooling.md'),
      ('mei', 'Parse collector timestamps', 'src/time/parse.ts'),
      ('lu', 'Show when a tile was last updated', 'src/ui/tiles.ts'),
      ('sam', 'Handle an unreachable collector', 'src/api/client.ts'),
      ('lu', 'Add a loading state to the tiles', 'src/ui/grid.css'),
      ('jon', 'Round readings to one decimal', 'src/units/round.ts'),
      ('ada', 'Write the quick start', 'README.md'),
      ('mei', 'Document the tile layout', 'docs/layout.md'),
    ]) {
      _commit(who, message, [file]);
    }
    _tag('v2.2.0');
    _switch('develop', from: 'main');
    _commit('jon', 'Start the 2.3 changelog', ['CHANGELOG.md']);

    _switch('feature/station-map', from: 'develop');
    _commit('mei', 'Add the station map panel', ['src/map/map.ts']);
    _switch('feature/alerts', from: 'develop');
    _commit('sam', 'Model weather alerts', ['src/alerts/alert.ts']);
    _switch('develop');
    _commit('ada', 'Cache the station list between refreshes', [
      'src/api/cache.ts',
    ]);
    _switch('feature/station-map');
    _commit('mei', 'Cluster nearby stations on the map', [
      'src/map/cluster.ts',
    ]);
    _switch('feature/alerts');
    _commit('sam', 'Raise frost and gust alerts', ['src/alerts/rules.ts']);
    _switch('feature/station-map');
    _commit('mei', 'Colour map pins by signal age', ['src/map/pins.ts']);
    _switch('develop');
    _merge('ada', 'feature/station-map');
    _switch('feature/alerts');
    _commit('sam', 'Show active alerts in the header', [
      'src/alerts/banner.ts',
    ]);
    _switch('develop');
    _commit('lu', 'Add the humidity and pressure tiles', ['src/ui/tiles.ts']);
    _merge('jon', 'feature/alerts');

    _switch('feature/units', from: 'develop');
    _commit('lu', 'Convert readings between metric and imperial', [
      'src/units/convert.ts',
    ]);
    _commit('lu', 'Remember the chosen unit system', ['src/units/store.ts']);
    _switch('develop');
    _commit('jon', 'Document the collector endpoints', ['docs/api.md']);
    _merge('ada', 'feature/units');

    _switch('main');
    _merge('ada', 'develop', 'Release 2.3.0');
    _tag('v2.3.0');

    _switch('feature/wind-rose', from: 'develop');
    _commit('mei', 'Sketch the wind rose chart', ['src/charts/wind-rose.ts']);
    _switch('feature/offline-cache', from: 'develop');
    _commit('sam', 'Register a service worker', ['src/offline/worker.ts']);
    _switch('fix/timezone-drift', from: 'develop');
    _commit('jon', 'Reproduce the timezone drift in a test', [
      'test/time.test.ts',
    ]);
    _switch('develop');
    _commit('ada', 'Tidy the tile spacing', ['src/ui/grid.css']);
    _switch('feature/wind-rose');
    _commit('mei', 'Bucket wind direction into 16 sectors', [
      'src/charts/sectors.ts',
    ]);
    _switch('feature/offline-cache');
    _commit('sam', 'Persist the last readings in IndexedDB', [
      'src/offline/db.ts',
    ]);
    _switch('develop');
    _commit('lu', 'Add keyboard focus styles to tiles', ['src/ui/focus.css']);
    _switch('fix/timezone-drift');
    _commit('jon', 'Store reading timestamps as UTC', ['src/time/utc.ts']);
    _commit('jon', 'Format times in the station timezone', [
      'src/time/format.ts',
    ]);
    _switch('develop');
    _merge('ada', 'fix/timezone-drift');

    _switch('feature/wind-rose');
    _commit('mei', 'Draw gust rings on the wind rose', ['src/charts/rings.ts']);
    _switch('release/2.4', from: 'develop');
    _commit('ada', 'Bump version to 2.4.0-rc.1', ['CHANGELOG.md']);
    _switch('develop');
    _commit('sam', 'Stream readings over server-sent events', [
      'src/api/stream.ts',
    ]);
    _switch('feature/offline-cache');
    _commit('sam', 'Serve cached readings while offline', [
      'src/offline/worker.ts',
    ]);
    _switch('release/2.4');
    _commit('lu', 'Fix the tile order on narrow screens', [
      'src/ui/narrow.css',
    ]);
    _switch('develop');
    _merge('ada', 'release/2.4');
    _switch('main');
    _merge('ada', 'release/2.4', 'Release 2.4.0');
    _tag('v2.4.0');

    _switch('develop');
    _commit('jon', 'Lazy-load the map bundle', ['src/map/lazy.ts']);
    _switch('feature/wind-rose');
    _commit('mei', 'Animate the wind rose between samples', [
      'src/charts/animate.ts',
    ]);
    _switch('feature/offline-cache');
    _commit('sam', 'Show an offline badge in the header', [
      'src/offline/badge.ts',
    ]);
    _switch('develop');
    _commit('lu', 'Add a high-contrast theme', ['src/ui/contrast.css']);
    _switch('fix/sensor-dropout', from: 'develop');
    _commit('jon', 'Ignore readings from silent sensors', [
      'src/station/dropout.ts',
    ]);
    _switch('develop');
    _commit('ada', 'Log collector latency per station', [
      'src/api/metrics.ts',
    ]);
    _merge('ada', 'fix/sensor-dropout');
    _git(['branch', '-q', '-d', 'fix/sensor-dropout']);

    _git(['init', '-q', '--bare', _origin], dir: _root.path);
    _git(['remote', 'add', 'origin', _origin]);
    _git([
      'push',
      '-q',
      '-u',
      'origin',
      'main',
      'develop',
      'release/2.4',
      'feature/wind-rose',
      'feature/offline-cache',
    ]);
    // Teammates' work that only origin has: main and develop fall behind.
    for (final (branch, who, message, file) in [
      ('main', 'jon', 'Hotfix: clamp negative rainfall', 'src/fix/rain.ts'),
      ('develop', 'mei', 'Label the map legend', 'src/map/legend.ts'),
    ]) {
      _switch('teammate', from: branch);
      _commit(who, message, [file]);
      _git(['push', '-q', 'origin', 'teammate:$branch']);
      _switch(branch);
      _git(['branch', '-q', '-D', 'teammate']);
    }
    _git(['fetch', '-q', 'origin']);

    _switch('develop');
    _write('src/ui/refresh.ts', _refreshSource);
    _edit('src/config.ts', 'refreshSeconds: 60', 'refreshSeconds: 90');
    _commit('ada', 'Debounce the dashboard refresh', ['docs/api.md']);
    _commit('ada', 'Add a station search box', ['src/ui/search.ts']);

    _git(['worktree', 'add', '-q', '../meridian-hotfix', 'fix/timezone-drift']);
  }

  void _dirty() {
    _append('src/ui/search.ts', 'export const searchDelayMs = 250;');
    _git([
      'stash',
      'push',
      '-q',
      '-m',
      'search delay experiment',
    ], env: _stamp('ada'));
    _append('src/api/stream.ts', 'export const reconnectLimit = 5;');
    _git([
      'stash',
      'push',
      '-q',
      '-m',
      'WIP: cap stream reconnects',
    ], env: _stamp('ada'));

    // Staged: two edits and one new file.
    _append('CHANGELOG.md', '- Station search box');
    _append('src/api/client.ts', 'export const timeoutMs = 8000;');
    _write(
      'src/station/status.ts',
      "export type Status = 'live' | 'stale' | 'offline';\n",
    );
    _git(['add', 'CHANGELOG.md', 'src/api/client.ts', 'src/station/status.ts']);

    // Unstaged: four files, station.ts with several separate hunks.
    final station = File('$path/src/station/station.ts');
    station.writeAsStringSync(
      station
          .readAsStringSync()
          .replaceFirst('MINUTES = 15', 'MINUTES = 10')
          .replaceFirst(
            '  return station.readings.at(-1);',
            '  const readings = station.readings.filter((r) => r.valid);\n'
                '  return readings.at(-1);',
          )
          .replaceFirst(
            r'return `${rounded} hectopascal`;',
            r'return `${rounded} hPa`;',
          )
          .replaceFirst(
            r'return `${rounded} kilometres`;',
            r'return `${rounded} km`;',
          ),
    );
    _append('src/ui/grid.css', '.tile--stale { opacity: 0.6; }');
    _append('README.md', 'Run `npm run dev` and open the dashboard.');
    _append('src/main.ts', 'export const bootedAt = Date.now();');

    // Untracked.
    _write('src/ui/sparkline.ts', 'export function sparkline() {}\n');
    _write('notes/todo.md', '- Calibrate the north station\n');
  }

  void _conflict() {
    void save(String who, String message) {
      _git(['add', '-A']);
      _git(['commit', '-q', '-m', message], env: _stamp(who));
    }

    _switch('feature/alert-tuning', from: 'develop');
    _edit('src/alerts/thresholds.ts', 'windGust: 17', 'windGust: 21');
    _edit('src/config.ts', 'refreshSeconds: 90', 'refreshSeconds: 30');
    save('sam', 'Tune gust alerts and refresh faster');
    _switch('develop');
    _edit('src/alerts/thresholds.ts', 'windGust: 17', 'windGust: 14');
    _edit('src/config.ts', 'refreshSeconds: 90', 'refreshSeconds: 120');
    save('lu', 'Lower the gust threshold and save battery');
    _git(
      ['merge', 'feature/alert-tuning'],
      env: _stamp('ada'),
      allowFailure: true,
    );
  }

  void _commitAll(String name, int hoursAgo, String message) {
    final date = DateTime.now()
        .toUtc()
        .subtract(Duration(hours: hoursAgo, minutes: 5))
        .toIso8601String();
    _git(['add', '-A']);
    _git(
      ['commit', '-q', '-m', message],
      env: {
        for (final role in ['AUTHOR', 'COMMITTER']) ...{
          'GIT_${role}_NAME': name,
          'GIT_${role}_EMAIL':
              '${name.split(' ').first.toLowerCase()}@meridian.dev',
          'GIT_${role}_DATE': date,
        },
      },
    );
  }

  static const _nora = 'Nora Lindqvist';
  static const _tomas = 'Tomas Reyes';

  /// The commit both branches of the conflicts start from, after some older
  /// ones.
  void _startUnits() {
    Directory(path).createSync();
    _git(['init', '-q', '-b', 'main']);
    for (final entry in {
      'user.name': _nora,
      'user.email': 'nora@meridian.dev',
      'core.autocrlf': 'false',
      'core.symlinks': 'false',
      'commit.gpgsign': 'false',
    }.entries) {
      _git(['config', entry.key, entry.value]);
    }
    void older(String name, int hoursAgo, String message) {
      _write('src/${message.toLowerCase().replaceAll(' ', '-')}.ts', '');
      _commitAll(name, hoursAgo, message);
    }

    older('Kofi Mensah', 170, 'Round pressure to one decimal');
    _switch('feature/offline-cache', from: 'main');
    older('Yuki Arai', 120, 'Keep the readings in the browser');
    older('Yuki Arai', 98, 'Show readings when the network drops');
    _switch('main');
    older(_tomas, 96, 'Speed up the map when zoomed out');
    final date = DateTime.now().toUtc().subtract(const Duration(hours: 74));
    _git(
      [
        'merge',
        '-q',
        '--no-ff',
        '-m',
        'Merge feature/offline-cache',
        'feature/offline-cache',
      ],
      env: {
        'GIT_AUTHOR_DATE': date.toIso8601String(),
        'GIT_COMMITTER_DATE': date.toIso8601String(),
      },
    );
    older('Kofi Mensah', 50, 'Release 2.4.0');
    _git(['tag', 'v2.4.0']);
    _write('src/units.ts', _units);
    _write('src/wind.ts', 'export const SECTORS = 8;\n');
    _commitAll(_tomas, 30, 'Convert the wind speed');
    _git(['branch', 'feature/wind-rose']);
  }

  static final _units = [
    "import type { Unit } from './types';",
    '',
    'export const CALM = 0.5;',
    '',
    for (final name in ['Speed', 'Pressure', 'Rainfall']) ...[
      'export function format$name(value: number, unit: Unit): string {',
      '  const rounded = Math.round(value * 10) / 10;',
      r'  return `${rounded} ${unit}`;',
      '}',
      '',
    ],
    'export const GUST = 14;',
    '',
  ].join('\n');

  void _changeUnits() {
    const calm = 'export const CALM = 0.5;\n';
    _edit(
      'src/units.ts',
      calm,
      '${calm}export const toKmh = (ms) => ms * 3.6;\n',
    );
    _edit('src/units.ts', 'GUST = 14', 'GUST = 17');
    _edit('src/wind.ts', '8', '12');
    _commitAll(_tomas, 2, 'Show the speed in km/h');
    _switch('feature/wind-rose');
    _edit(
      'src/units.ts',
      calm,
      '${calm}export const toKnots = (ms) => ms * 1.94384;\n',
    );
    _edit('src/units.ts', 'GUST = 14', 'GUST = 21');
    _edit('src/wind.ts', '8', '16');
    _commitAll(_nora, 3, 'Draw the wind rose in knots');
    _write('src/rose.ts', 'export const RINGS = 4;\n');
    _commitAll(_nora, 3, 'Add the rings of the rose');
  }

  void _changeOthers() {
    // Links by their mode in the index: Windows may not let a test make one.
    void change(int colour, String link, String legacy) {
      File('$path/assets/station.png')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(_badge(colour));
      _write('docs/latest', link);
      _write('src/legacy.ts', legacy);
      _git(['add', '-A']);
      final id = _git(['hash-object', '-w', 'docs/latest']).trim();
      _git([
        'update-index',
        '--add',
        '--cacheinfo',
        '120000,$id,docs/latest',
      ]);
    }

    _switch('main');
    change(0x7a7a7a, 'releases/2.3', 'export const LEGACY = true;\n');
    _commitAll(_tomas, 28, 'Add the station badge');
    _git(['branch', '-q', '-f', 'feature/wind-rose', 'main']);
    change(0xc8502a, 'releases/2.4', 'export const LEGACY = true;\n');
    _git(['rm', '-q', '-f', 'src/legacy.ts']);
    _commitAll(_tomas, 2, 'Drop the legacy units');
    _switch('feature/wind-rose');
    change(
      0x2a7ac8,
      'releases/next',
      'export const LEGACY = true;\nexport const KNOTS = 1.94384;\n',
    );
    _commitAll(_nora, 3, 'Teach the legacy units knots');
  }

  /// A PNG of a disc of [colour].
  static List<int> _badge(int colour) {
    const size = 160;
    final pixels = BytesBuilder();
    for (var y = 0; y < size; y++) {
      pixels.addByte(0);
      for (var x = 0; x < size; x++) {
        final (dx, dy) = (x - size / 2, y - size / 2);
        final inside = dx * dx + dy * dy < size * size / 5;
        pixels.add([
          colour >> 16,
          colour >> 8 & 0xff,
          colour & 0xff,
          if (inside) 0xff else 0,
        ]);
      }
    }
    List<int> number(int value) => [
      for (final shift in [24, 16, 8, 0]) value >> shift & 0xff,
    ];
    List<int> chunk(String type, List<int> data) {
      final body = [...ascii.encode(type), ...data];
      var crc = 0xffffffff;
      for (final byte in body) {
        crc ^= byte;
        for (var bit = 0; bit < 8; bit++) {
          crc = crc.isOdd ? crc >> 1 ^ 0xedb88320 : crc >> 1;
        }
      }
      return [...number(data.length), ...body, ...number(crc ^ 0xffffffff)];
    }

    return [
      ...[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
      ...chunk('IHDR', [...number(size), ...number(size), 8, 6, 0, 0, 0]),
      ...chunk('IDAT', zlib.encode(pixels.takeBytes())),
      ...chunk('IEND', const []),
    ];
  }

  void _buildMockup() {
    Directory(path).createSync();
    _git(['init', '-q', '-b', 'main']);
    for (final entry in {
      'user.name': 'Nora Lindqvist',
      'user.email': 'nora@meridian.dev',
      'core.autocrlf': 'false',
      'commit.gpgsign': 'false',
    }.entries) {
      _git(['config', entry.key, entry.value]);
    }
    const people = {
      'N': 'Nora Lindqvist',
      'T': 'Tomas Reyes',
      'I': 'Ines Moreau',
      'K': 'Kofi Mensah',
      'Y': 'Yuki Arai',
    };
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final stream = StringBuffer();
    var mark = 0;
    int commit(
      String who,
      int hoursAgo,
      String message, [
      List<int> parents = const [],
    ]) {
      final name = people[who]!;
      final email = '${name.split(' ').first.toLowerCase()}@meridian.dev';
      final stamp = '$name <$email> ${now - hoursAgo * 3600} +0000';
      stream
        ..writeln('commit refs/heads/main')
        ..writeln('mark :${++mark}')
        ..writeln('author $stamp')
        ..writeln('committer $stamp')
        ..writeln('data ${utf8.encode(message).length}')
        ..writeln(message);
      if (parents.isNotEmpty) stream.writeln('from :${parents.first}');
      for (final parent in parents.skip(1)) {
        stream.writeln('merge :$parent');
      }
      // Something for the working copy to change.
      if (parents.isEmpty) {
        for (final (file, _) in _mockupChanges) {
          stream
            ..writeln('M 644 inline $file')
            ..writeln('data 1')
            ..writeln('x');
        }
      }
      return mark;
    }

    var older = commit('K', 24 * 1300, 'Start the dashboard');
    for (var i = 1; i < 1268; i++) {
      older = commit(
        people.keys.elementAt(i % people.length),
        24 * (1300 - i),
        'Tune the readings of station $i',
        [older],
      );
    }
    final q = commit('T', 216, 'Load the map tiles after the readings', [
      older,
    ]);
    final o = commit('I', 192, 'Move unit labels next to the values', [q]);
    final n = commit('T', 168, 'Update the station list', [o]);
    final m = commit('K', 144, 'Round pressure to one decimal', [n]);
    final l = commit('Y', 120, 'Store readings in IndexedDB', [m]);
    final k = commit('T', 97, 'Speed up the map when zoomed out', [m]);
    final j = commit('Y', 96, 'Keep readings when the network drops', [l]);
    final i = commit('K', 72, 'Merge feature/offline-cache', [k, j]);
    final h = commit('I', 49, 'Reproduce the drift with a failing test', [i]);
    final g = commit('K', 48, 'Release 2.4.0', [i]);
    final f = commit('N', 27, 'Add the wind sensor to the station model', [g]);
    final e = commit('I', 26, 'Read sunrise in the station\u2019s time zone', [
      h,
    ]);
    final d = commit('I', 25, 'Merge fix/timezone-drift', [g, e]);
    final c = commit('N', 5, 'Group wind samples by sector', [f]);
    final b = commit('N', 3, 'Draw the wind rose from hourly averages', [c]);
    final a = commit('T', 2, 'Show the station name in the tab title', [d]);
    for (final (ref, target) in [
      ('refs/heads/main', a),
      ('refs/heads/feature/wind-rose', b),
      ('refs/heads/fix/timezone-drift', e),
      ('refs/tags/v2.4.0', g),
    ]) {
      stream
        ..writeln('reset $ref')
        ..writeln('from :$target')
        ..writeln();
    }
    final history = File('${_root.path}/history')..writeAsStringSync('$stream');
    final import = Process.runSync(
      'git',
      ['-c', 'alias.load=!git fast-import --quiet < "$_shellHistory"', 'load'],
      workingDirectory: path,
      environment: _env,
    );
    if (import.exitCode != 0) throw StateError('${import.stderr}');
    history.deleteSync();
    _git(['switch', '-q', 'feature/wind-rose']);

    _git(['init', '-q', '--bare', _origin], dir: _root.path);
    _git(['remote', 'add', 'origin', _origin]);
    _git(['push', '-q', '-u', 'origin', 'main']);
    // The three commits of the branch wait to be pushed.
    _git([
      'push',
      '-q',
      'origin',
      'v2.4.0^{commit}:refs/heads/feature/wind-rose',
    ]);
    _git(['fetch', '-q', 'origin']);
    _git(['branch', '-q', '-u', 'origin/feature/wind-rose']);
    useGitHubOrigin();
    for (final message in ['Try hourly buckets', 'Compass labels']) {
      _write(_mockupChanges.first.$1, message);
      _git(['stash', 'push', '-q', '-m', message]);
    }
    for (final (file, content) in _mockupChanges) {
      _write(file, content);
    }
  }

  String get _shellHistory => '${_root.path}/history'.replaceAll(r'\', '/');

  static const _mockupChanges = [
    ('src/wind/rose.ts', 'a'),
    ('src/wind/sectors.ts', 'b'),
    ('src/wind/rose.test.ts', 'c'),
    ('src/units.ts', 'd'),
    ('src/station/panel.vue', 'e'),
    ('docs/wind.md', 'f'),
    ('src/wind/old-rose.ts', 'g'),
  ];
}
