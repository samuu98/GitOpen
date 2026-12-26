import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:path/path.dart' as p;

/// Run by git on the todo list it generated. Accepts only the branch and the
/// commits the plan was made for, then puts the app's folder next to the list
/// and replaces the list.
const _sequenceEditor = r'''
stage=${0%/*}
state=${1%/*}
refuse() {
  : > "$stage/refused"
  exit 1
}
read -r comment < "$stage/comment"
read -r name < "$state/head-name"
read -r expected < "$stage/head-name"
[ "$name" = "$expected" ] || refuse
exec 3< "$stage/commits"
while read -r verb sha rest; do
  case $verb in
    '' | "$comment"*) continue ;;
    p | pick) ;;
    *) refuse ;;
  esac
  read -r full <&3 || refuse
  case $full in
    "$sha"*) ;;
    *) refuse ;;
  esac
done < "$1"
read -r full <&3 && refuse
cp -R "$stage/keep" "$state/gitopen" && cp "$stage/todo" "$1" || exit 1
: > "$stage/accepted"
''';

/// Run by git on each commit message. Finds the commit in git's own files and
/// writes the message typed for it, or leaves the one git proposes. A message
/// it wrote is noted with the commit HEAD was at, which stays there when the
/// commit then fails, and in the folder given for the running step, because
/// git removes its own when the rebase ends.
const _messageEditor = r'''
own=${0%/*}
state=${own%/*}
id=
if [ -s "$state/current-fixups" ]; then
  while read -r verb sha rest || [ -n "$verb" ]; do
    if [ -f "$own/fold-$sha" ]; then
      read -r id < "$own/fold-$sha"
    fi
  done < "$state/current-fixups"
else
  while read -r verb sha rest || [ -n "$verb" ]; do
    case $verb in
      r | reword) id=$sha ;;
      *) id= ;;
    esac
  done < "$state/done"
fi
[ -n "$id" ] && [ -f "$own/message-$id" ] || exit 0
cp "$own/message-$id" "$2" &&
  git rev-parse HEAD > "$own/applied-$id" &&
  : > "$1/$id"
''';

/// Letters are left out: a todo command would read as a comment.
const _commentChars = '#;@!%^&|:~+=*-_.,/?<>()[]{}\$\'"`0123456789';

/// A character no line of [messages] begins with, so that git takes none of
/// them for a comment; null when there is none.
String? commentCharFor(Iterable<String> messages) {
  final used = {
    for (final message in messages)
      for (final line in const LineSplitter().convert(message))
        if (line.isNotEmpty) line[0],
  };
  return _commentChars.split('').where((c) => !used.contains(c)).firstOrNull;
}

/// Git's folder for the rebase in progress in the worktree of [gitDir].
Directory? rebaseFolder(String gitDir) => [
  for (final name in ['rebase-merge', 'rebase-apply'])
    Directory(p.join(gitDir, name)),
].where((folder) => folder.existsSync()).firstOrNull;

/// The files of a rebase about to start, in a folder of its own. They become
/// git's when [_sequenceEditor] accepts the todo list.
final class RebaseStage {
  RebaseStage(this._folder);
  final Directory _folder;

  void write({
    required String gitDir,
    required String? branch,
    required List<String> commits,
    required String todo,
    required String comment,
    required bool ownCleanup,
    required List<PlannedMessage> messages,
    required String? point,
    String? interactiveHead,
    String? added,
  }) {
    _write('head-name', '${branch ?? 'detached HEAD'}\n');
    _write('commits', commits.map((sha) => '$sha\n').join());
    _write('todo', todo);
    _write('sequence.sh', _sequenceEditor);
    _write('keep/editor.sh', _messageEditor);
    _write('comment', '$comment\n');
    final settings = [
      'i18n.commitEncoding=UTF-8',
      'core.commentChar=$comment',
      // With a clean-up the user chose, git can keep its own comments in the
      // message of a squash. A pick still follows the user's setting: there,
      // this value changes nothing.
      if (ownCleanup) 'commit.cleanup=default',
    ];
    _write('keep/config', settings.join('\n'));
    if (point != null) _write('keep/point', point);
    if (interactiveHead != null) {
      _write('keep/interactive-head', interactiveHead);
    }
    if (added != null) _write('keep/added', added);
    for (final PlannedMessage(:commit, :text, :folds) in messages) {
      _write('keep/message-${commit.value}', '$text\n');
      for (final sha in folds) {
        _write('keep/fold-${sha.value}', '${commit.value}\n');
      }
    }
    Directory(_path('applied')).createSync();
    environment = {
      'GIT_SEQUENCE_EDITOR': _sh(_path('sequence.sh')),
      'GIT_EDITOR': _editor(
        p.join(gitDir, 'rebase-merge', 'gitopen'),
        _path('applied'),
      ),
    };
    config = _options(settings);
  }

  late final Map<String, String> environment;
  late final List<String> config;

  /// Whether git's list was not the expected one.
  bool get refused => File(_path('refused')).existsSync();

  /// Whether the rebase in progress is the one started from here.
  bool get accepted => File(_path('accepted')).existsSync();

  bool applied(CommitSha commit) =>
      File(p.join(_path('applied'), commit.value)).existsSync();

  String _path(String name) => p.join(_folder.path, name);
  void _write(String name, String content) => _writeFile(_path(name), content);
}

/// What the app keeps in git's folder for a rebase it started. Git removes it
/// with the rest when the rebase ends, wherever it is ended from.
final class RebaseNotes {
  RebaseNotes._(this._folder);

  /// The notes of the rebase in progress, when the app started it.
  static RebaseNotes? of(String gitDir) {
    final folder = rebaseFolder(gitDir);
    if (folder == null) return null;
    final notes = Directory(p.join(folder.path, 'gitopen'));
    return notes.existsSync() ? RebaseNotes._(notes) : null;
  }

  /// Keeps [point] with a rebase that was not scripted.
  static void keepPoint(Directory rebase, String point) =>
      _writeFile(p.join(rebase.path, 'gitopen', 'point'), point);

  final Directory _folder;

  String? get point => _read('point');

  /// The original tip when the user planned the replay in the rebase dialog.
  String? get interactiveHead => _read('interactive-head');

  /// The commit whose changes this rebase adds to another one.
  String? get added => _read('added');

  /// Options and environment of a later step, whose applied messages are
  /// noted in [marks].
  ({List<String> config, Map<String, String> environment}) step(
    Directory marks,
  ) => switch (_read('config')) {
    null => (config: const [], environment: const {}),
    final settings => (
      config: _options(const LineSplitter().convert(settings)),
      environment: {'GIT_EDITOR': _editor(_folder.path, marks.path)},
    ),
  };

  List<UnappliedMessage> get unapplied => [
    for (final name in _names('message-'))
      if (!File(p.join(_folder.path, 'applied-$name')).existsSync())
        UnappliedMessage(
          CommitSha(name),
          _read('message-$name')!.trimRight(),
        ),
  ];

  /// Forgets that a message was applied when the commit it was written for
  /// failed: HEAD is still at [head], whose message is [message].
  void settle(String head, String message) {
    for (final name in _names('applied-')) {
      if (_read('applied-$name')!.trim() == head &&
          _read('message-$name')!.trim() != message.trim()) {
        File(p.join(_folder.path, 'applied-$name')).deleteSync();
      }
    }
  }

  List<String> _names(String prefix) => [
    for (final file in _folder.listSync().whereType<File>())
      if (p.basename(file.path) case final name when name.startsWith(prefix))
        name.substring(prefix.length),
  ];

  String? _read(String name) {
    final file = File(p.join(_folder.path, name));
    return file.existsSync() ? file.readAsStringSync() : null;
  }
}

/// Whether git has not run any command of the rebase in [folder] yet.
bool nothingDone(Directory folder) {
  final done = File(p.join(folder.path, 'done'));
  return !done.existsSync() || done.lengthSync() == 0;
}

/// Whether the rebase in [folder] stopped on a command that adds a commit, and
/// the next one that touches commits folds into it.
bool nextFoldsIntoCurrent(Directory folder) {
  const folds = {'f', 'fixup', 's', 'squash'};
  const picks = {'p', 'pick', 'r', 'reword', 'e', 'edit'};
  const others = {'m', 'merge', 't', 'reset'};
  Iterable<String> verbs(String name) {
    final file = File(p.join(folder.path, name));
    if (!file.existsSync()) return const [];
    return const LineSplitter()
        .convert(utf8.decode(file.readAsBytesSync(), allowMalformed: true))
        .map((line) => line.trimLeft().split(RegExp(r'\s')).first)
        .where((verb) => {...folds, ...picks, ...others}.contains(verb));
  }

  return picks.contains(verbs('done').lastOrNull) &&
      folds.contains(verbs('git-rebase-todo').firstOrNull);
}

/// The commits the rebase in [folder] has still to make, oldest first.
List<String> waitingCommits(Directory folder) {
  final file = File(p.join(folder.path, 'git-rebase-todo'));
  if (!file.existsSync()) return const [];
  return [
    for (final line in latin1.decode(file.readAsBytesSync()).split('\n'))
      ?_waiting.firstMatch(line)?[1],
  ];
}

final _waiting = RegExp(
  r'^\s*(?:p|pick|r|reword|e|edit|s|squash|f|fixup)\s+(?:-[cC]\s+)?'
  '([0-9a-f]{40}(?:[0-9a-f]{24})?)(?![0-9a-f])',
);

List<String> _options(List<String> settings) => [
  for (final setting in settings) ...['-c', setting],
];

String _editor(String folder, String marks) =>
    '${_sh(p.join(folder, 'editor.sh'))} ${shellWord(marks)}';

String _sh(String script) => 'sh ${shellWord(script)}';

/// [path] as one word for `sh`; forward slashes suit the one of Windows too.
String shellWord(String path) {
  final posix = Platform.isWindows ? path.replaceAll(r'\', '/') : path;
  return "'${posix.replaceAll("'", r"'\''")}'";
}

void _writeFile(String path, String content) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsStringSync(content);
