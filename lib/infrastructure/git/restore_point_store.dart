import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

/// The author of the commits restore points are made of.
const restorePointEmail = 'gitopen@localhost';

/// The author and the committer of the commits only a preview needs, made at
/// the start of 1970.
const previewEmail = 'preview';

/// Restore points are written by the app, whatever identity the user has set.
const _identity = {
  'GIT_AUTHOR_NAME': 'GitOpen',
  'GIT_AUTHOR_EMAIL': restorePointEmail,
  'GIT_COMMITTER_NAME': 'GitOpen',
  'GIT_COMMITTER_EMAIL': restorePointEmail,
};

/// Where the commits a restore point needs are kept from `git gc`.
const keepRefPrefix = 'refs/gitopen/keep/';

/// Where the annotated tags it needs are, which a commit cannot hold, and the
/// second of two commits.
const keepTagPrefix = 'refs/gitopen/keep-tags/';

/// The tree without files, which git knows without having it, by the length of
/// the names of the repository.
const _emptyTree = {
  40: '4b825dc642cb6eb9a060e54bf8d69288fbee4904',
  64: '6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321',
};

/// The two stores of the restore points of one repository.
///
/// File contents live in a private bare repository next to the user's own
/// objects, one commit per point, so no push of the user's repository can
/// carry them. Commits live in the user's repository, held by a ref on an
/// empty commit that has them as parents.
final class RestorePointStore {
  RestorePointStore(this._runner, this.repoDir, String commonDir)
    : _home = p.join(commonDir, 'gitopen');

  final GitProcessRunner _runner;

  /// Folder git commands on the user's repository run in.
  final String repoDir;
  final String _home;

  String get path => p.join(_home, 'undo.git');

  String _ref(String id) => 'refs/points/$id';

  Future<void> create() async {
    await _hide();
    if (File(p.join(path, 'HEAD')).existsSync()) return;
    final format = (await _runner.run(repoDir, [
      'rev-parse',
      '--show-object-format',
    ])).trim();
    await _runner.run(repoDir, [
      'init',
      '-q',
      '--bare',
      '--template=',
      '--object-format=$format',
      '--',
      path,
    ]);
  }

  /// Files of the user nobody else can read are saved here, so nobody else can
  /// open the folder. The group can where the repository itself is shared.
  Future<void> _hide() async {
    if (Platform.isWindows) return;
    final home = await Directory(_home).create(recursive: true);
    final shared = home.parent.statSync().mode & 0x10 != 0;
    if (home.statSync().mode & (shared ? 0x7 : 0x3F) == 0) return;
    await Process.run('chmod', [if (shared) 'o=' else 'go=', '--', _home]);
  }

  Future<String> _private(
    List<String> args, {
    List<int> input = const [],
    Map<String, String> environment = const {},
  }) => _runner.runWithInput(
    _home,
    ['--git-dir=$path', ...args],
    input,
    environment: environment,
  );

  /// Copies [blobs] of the repository [gitArgs] select at [dir] here.
  Future<void> saveBlobs(
    String dir,
    List<String> gitArgs,
    Set<String> blobs,
  ) => _copy(dir, gitArgs, _home, ['--git-dir=$path'], blobs);

  /// Puts saved [blobs] back in the user's repository.
  Future<void> returnBlobs(String dir, Set<String> blobs) =>
      _copy(_home, ['--git-dir=$path'], dir, const [], blobs);

  Future<void> _copy(
    String fromDir,
    List<String> from,
    String toDir,
    List<String> to,
    Set<String> blobs,
  ) async {
    if (blobs.isEmpty) return;
    final readArgs = [...from, 'pack-objects', '-q', '--stdout', '--window=0'];
    final writeArgs = [...to, 'unpack-objects', '-q'];
    final reader = await _runner.start(fromDir, readArgs);
    final writer = await _runner.start(toDir, writeArgs);
    final (readError, _, writeError, sent, piped, readExit, writeExit) = await (
      reader.stderr.transform(gitOutputDecoder).join(),
      writer.stdout.drain<void>(),
      writer.stderr.transform(gitOutputDecoder).join(),
      writeGitInput(reader, utf8.encode('${blobs.join('\n')}\n')),
      writer.stdin
          .addStream(reader.stdout)
          .then((_) => writer.stdin.close())
          .then<IOException?>(
            (_) => null,
            onError: (Object error) => error as IOException,
          ),
      reader.exitCode,
      writer.exitCode,
    ).wait;
    if (readExit != 0) throw GitProcessException(readArgs, readExit, readError);
    if (writeExit != 0) {
      throw GitProcessException(writeArgs, writeExit, writeError);
    }
    if (sent ?? piped case final error?) {
      throw GitProcessException(writeArgs, -1, 'Could not copy data: $error');
    }
  }

  /// Keeps [commits] and annotated [tags] of the user's repository until the
  /// point is deleted.
  Future<void> keep(
    String id,
    Set<String> commits, {
    Set<String> tags = const {},
  }) async {
    // Two refs cost less than one commit that has both as parents.
    if (commits.length <= 2) {
      try {
        return await _keepRefs(id, [
          commits.firstOrNull ?? 'HEAD',
          ...commits.skip(1),
          ...tags,
        ]);
      } on GitProcessException {
        // There is no commit yet.
        if (commits.isNotEmpty) rethrow;
      }
    }
    final tree =
        _emptyTree[commits.firstOrNull?.length] ??
        (await _runner.runWithInput(repoDir, [
          'hash-object',
          '-t',
          'tree',
          '-w',
          '--stdin',
        ], const [])).trim();
    final commit = (await _runner.runWithInput(
      repoDir,
      [
        'commit-tree',
        tree,
        for (final commit in commits) ...['-p', commit],
      ],
      utf8.encode('GitOpen restore point $id\n'),
      environment: _identity,
    )).trim();
    await _keepRefs(id, [commit, ...tags]);
  }

  Future<void> _keepRefs(String id, List<String> objects) =>
      _runner.runWithStdin(
        repoDir,
        ['-c', 'core.logAllRefUpdates=false', 'update-ref', '--stdin'],
        [
          'update $keepRefPrefix$id ${objects.first}\n',
          for (final (i, object) in objects.skip(1).indexed)
            'update $keepTagPrefix$id/$i $object\n',
        ].join(),
      );

  /// Writes the point's [state] over its [files], as one commit whose message
  /// is [summary]. [files] maps the saved blobs to whether they are
  /// executable; without it, those already saved stay.
  Future<void> write(
    String id, {
    required Map<String, dynamic> summary,
    required Map<String, dynamic> state,
    Set<(String, bool)>? files,
  }) async {
    if (files?.isEmpty ?? false) return _writeState(id, summary, state);
    final stateBlob = (await _private([
      'hash-object',
      '-w',
      '--stdin',
    ], input: utf8.encode(jsonEncode(state)))).trim();
    // Without --missing, mktree fails when an object did not reach the store.
    final filesTree = files == null
        ? (await _private(['rev-parse', '${_ref(id)}:files'])).trim()
        : (await _private(
            ['mktree', '-z'],
            input: utf8.encode(
              files.map((file) {
                final (sha, executable) = file;
                return '${executable ? '100755' : '100644'} blob $sha\t'
                    '${_name(sha, executable: executable)}\x00';
              }).join(),
            ),
          )).trim();
    final tree = (await _private(
      ['mktree', '-z'],
      input: utf8.encode(
        [
          '100644 blob $stateBlob\tstate.json\x00',
          '040000 tree $filesTree\tfiles\x00',
        ].join(),
      ),
    )).trim();
    final commit = (await _private(
      ['commit-tree', tree],
      input: utf8.encode('${jsonEncode(summary)}\n'),
      environment: _identity,
    )).trim();
    await _private(['update-ref', _ref(id), commit]);
  }

  /// [write] for a point without files, in one command: most actions only move
  /// refs, and every one of them waits for its point.
  Future<void> _writeState(
    String id,
    Map<String, dynamic> summary,
    Map<String, dynamic> state,
  ) async {
    final message = utf8.encode('${jsonEncode(summary)}\n');
    final content = utf8.encode(jsonEncode(state));
    await _private(
      // Straight to a pack: taking it apart is one more process.
      [
        '-c',
        'fastimport.unpackLimit=1',
        'fast-import',
        '--quiet',
        '--force',
        '--date-format=now',
      ],
      input: [
        ...utf8.encode(
          'commit ${_ref(id)}\n'
          'committer GitOpen <gitopen@localhost> now\n'
          'data ${message.length}\n',
        ),
        ...message,
        ...utf8.encode(
          'deleteall\n'
          'M 100644 inline state.json\n'
          'data ${content.length}\n',
        ),
        ...content,
        ...utf8.encode('\ndone\n'),
      ],
    );
  }

  String _name(String sha, {required bool executable}) =>
      executable ? '${sha}x' : sha;

  Future<Map<String, dynamic>> read(String id) async =>
      jsonDecode(await _private(['cat-file', 'blob', '${_ref(id)}:state.json']))
          as Map<String, dynamic>;

  /// The states of the points [ids], as [read] gives them, in one command.
  Future<Map<String, Map<String, dynamic>>> readAll(List<String> ids) async {
    if (ids.isEmpty) return const {};
    final result = await _runner.runWithInputBytes(
      _home,
      ['--git-dir=$path', 'cat-file', '--batch'],
      utf8.encode([for (final id in ids) '${_ref(id)}:state.json\n'].join()),
    );
    return Isolate.run(() {
      final states = <String, Map<String, dynamic>>{};
      var at = 0;
      for (final id in ids) {
        final end = result.indexOf(10, at);
        if (end < 0) break;
        final header = utf8.decode(result.sublist(at, end)).split(' ');
        at = end + 1;
        // `<name> missing` has no content.
        final size = header.length == 3 ? int.tryParse(header[2]) : null;
        if (size == null) continue;
        states[id] =
            jsonDecode(utf8.decode(result.sublist(at, at + size)))
                as Map<String, dynamic>;
        at += size + 1;
      }
      return states;
    });
  }

  /// The ids of the points, read without starting git. Null when git keeps the
  /// refs in another way.
  List<String>? ids() {
    final folder = Directory(p.join(path, 'refs', 'points'));
    final packed = File(p.join(path, 'packed-refs'));
    if (Directory(p.join(path, 'reftable')).existsSync()) return null;
    const prefix = ' refs/points/';
    return [
      if (folder.existsSync())
        for (final file in folder.listSync()) p.basename(file.path),
      if (packed.existsSync())
        for (final line in packed.readAsLinesSync())
          if (line.indexOf(prefix) case final at when at > 0)
            line.substring(at + prefix.length),
    ];
  }

  /// Summary of each complete point, by id. A point needs both stores.
  Future<Map<String, Map<String, dynamic>>> summaries() async {
    if (!File(p.join(path, 'HEAD')).existsSync()) return const {};
    final kept = await _keptIds();
    final out = await _private([
      'for-each-ref',
      '--format=%(refname:lstrip=2) %(contents:subject)',
      'refs/points',
    ]);
    return {
      for (final line in const LineSplitter().convert(out))
        if (line.indexOf(' ') case final space when space > 0)
          if (kept.contains(line.substring(0, space)))
            line.substring(0, space):
                jsonDecode(line.substring(space + 1)) as Map<String, dynamic>,
    };
  }

  Future<Set<String>> _keptIds() async => const LineSplitter()
      .convert(
        await _runner.run(repoDir, [
          'for-each-ref',
          '--format=%(refname:lstrip=3)',
          keepRefPrefix,
        ]),
      )
      .toSet();

  Future<Iterable<String>> _keptTags(Set<String> ids) async =>
      const LineSplitter()
          .convert(
            await _runner.run(repoDir, [
              'for-each-ref',
              '--format=%(refname)',
              keepTagPrefix,
            ]),
          )
          .where((ref) => ids.contains(ref.split('/')[3]));

  /// Ids present in either store, so a half-written point can be removed.
  Future<Set<String>> allIds() async => {
    ...await _keptIds(),
    if (File(p.join(path, 'HEAD')).existsSync())
      ...const LineSplitter().convert(
        await _private([
          'for-each-ref',
          '--format=%(refname:lstrip=2)',
          'refs/points',
        ]),
      ),
  };

  /// Joins the packs of the points once they are many.
  Future<void> joinPacks() async {
    final packs = Directory(p.join(path, 'objects', 'pack'));
    if (!packs.existsSync()) return;
    final count = packs
        .listSync()
        .where((file) => file.path.endsWith('.pack'))
        .length;
    // An object without a ref yet may be of a point being written now.
    if (count > 100) await _private(['repack', '-A', '-d', '-q']);
  }

  Future<void> delete(Set<String> ids) async {
    if (ids.isEmpty) return;
    await _private(
      ['update-ref', '--stdin'],
      input: utf8.encode([for (final id in ids) 'delete ${_ref(id)}\n'].join()),
    );
    await _runner.runWithStdin(
      repoDir,
      ['update-ref', '--stdin'],
      [
        for (final id in ids) 'delete $keepRefPrefix$id\n',
        for (final ref in await _keptTags(ids)) 'delete $ref\n',
      ].join(),
    );
    for (final id in ids) {
      final journal = _journal(id);
      if (journal.existsSync()) journal.deleteSync();
    }
    // Objects of a point being written now have no ref yet.
    await _private(['prune', '--expire=1.hour.ago']);
  }

  /// Writes the raw bytes of [files] in the new folder [into], and returns
  /// where each one is.
  Future<Map<(String, bool), String>> extract(
    Set<(String, bool)> files,
    Directory into,
  ) async {
    if (files.isEmpty) return const {};
    final index = p.join(into.path, 'index');
    final work = await Directory(p.join(into.path, 'files')).create();
    final environment = {
      'GIT_INDEX_FILE': index,
      'GIT_ATTR_NOSYSTEM': '1',
    };
    Future<void> run(List<String> args, String input) => _runner.runWithInput(
      work.path,
      [
        '--git-dir=$path',
        '--work-tree=${work.path}',
        // The bytes must come out as they went in.
        for (final setting in [
          'core.autocrlf=false',
          'core.eol=lf',
          'core.longpaths=true',
          'core.attributesFile=${p.join(into.path, 'none')}',
        ]) ...['-c', setting],
        ...args,
      ],
      utf8.encode(input),
      environment: environment,
    );
    await run(
      ['update-index', '-z', '--index-info'],
      files.map((file) {
        final (sha, executable) = file;
        return '${executable ? '100755' : '100644'} $sha 0\t'
            '${_name(sha, executable: executable)}\x00';
      }).join(),
    );
    await run(['checkout-index', '-q', '-a', '-f'], '');
    return {
      for (final (sha, executable) in files)
        (sha, executable): p.join(
          work.path,
          _name(sha, executable: executable),
        ),
    };
  }

  /// A new folder for temporary files on the same disk as the repository.
  Future<Directory> temporary() async {
    await Directory(_home).create(recursive: true);
    return Directory(_home).createTemp('tmp-');
  }

  File _journal(String id) => File(p.join(_home, 'journal', id));

  Future<void> log(String id, String step, {required bool done}) async {
    final journal = _journal(id);
    await journal.parent.create(recursive: true);
    await journal.writeAsString(
      '${jsonEncode({'step': step, 'done': done})}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  /// Steps of point [id] in order: `about to` ones have `done` false.
  Future<List<({String step, bool done})>> journal(String id) async {
    final journal = _journal(id);
    if (!journal.existsSync()) return const [];
    final steps = <({String step, bool done})>[];
    for (final line in await journal.readAsLines()) {
      try {
        final json = jsonDecode(line) as Map<String, dynamic>;
        steps.add((step: json['step'] as String, done: json['done'] as bool));
      } on FormatException {
        // The app died while writing this line.
      }
    }
    return steps;
  }
}
