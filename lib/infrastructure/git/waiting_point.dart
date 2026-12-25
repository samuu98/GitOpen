import 'dart:convert';
import 'dart:io';

import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:path/path.dart' as p;

/// The restore point of an action that stopped at something the person has to
/// solve, in a file next to what git keeps of the operation. It is of the
/// operation as long as this one is at the same place.
final class WaitingPoint {
  const WaitingPoint({
    required this.point,
    required this.head,
    this.operation = '',
  });

  /// Next to [operationHead].
  static const file = 'gitopen-operation.json';

  /// For a stash that was applied, of which git keeps nothing.
  static const stashFile = 'gitopen-stash.json';

  static const heads = ['MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD'];

  final String point;

  /// Where HEAD was.
  final String? head;

  /// See [operationHead].
  final String operation;

  /// What the merge, the cherry-pick or the revert in progress is about, or
  /// null when there is none.
  static String? operationHead(String gitDir) => [
    for (final name in heads)
      if (File(p.join(gitDir, name)) case final file when file.existsSync())
        '$name ${file.readAsStringSync().trim()}',
  ].firstOrNull;

  /// Whether git waits for the person in an operation of any kind.
  static bool inProgress(String gitDir) =>
      operationHead(gitDir) != null ||
      _isSeries(gitDir) ||
      rebaseFolder(gitDir) != null;

  /// Whether the commit in progress is one of a list, which the app never
  /// starts.
  static bool _isSeries(String gitDir) =>
      Directory(p.join(gitDir, 'sequencer')).existsSync();

  /// The one of the operation in progress, with HEAD at [head]. One of an
  /// operation that ended or went on elsewhere is deleted.
  static WaitingPoint? current(String gitDir, String? head) {
    final noted = read(gitDir, file);
    if (noted != null &&
        noted.head == head &&
        noted.operation == operationHead(gitDir) &&
        !_isSeries(gitDir) &&
        rebaseFolder(gitDir) == null) {
      return noted;
    }
    delete(gitDir, file);
    return null;
  }

  /// The one in [name] of [gitDir]. One that cannot be read is none.
  static WaitingPoint? read(String gitDir, String name) {
    try {
      final json = jsonDecode(File(p.join(gitDir, name)).readAsStringSync());
      return switch (json) {
        {
          'version': 1,
          'point': final String point,
          'head': final String? head,
          'operation': final String operation,
        } =>
          WaitingPoint(point: point, head: head, operation: operation),
        _ => null,
      };
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  void write(String gitDir, String name) {
    final path = p.join(gitDir, name);
    File('$path.new')
      ..writeAsStringSync(
        jsonEncode({
          'version': 1,
          'point': point,
          'head': head,
          'operation': operation,
        }),
        flush: true,
      )
      ..renameSync(path);
  }

  static void delete(String gitDir, String name) {
    final file = File(p.join(gitDir, name));
    if (file.existsSync()) file.deleteSync();
  }
}
