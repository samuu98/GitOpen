import 'package:equatable/equatable.dart';

import 'package:gitopen/domain/commits/commit_sha.dart';

final class Stash extends Equatable {
  const Stash({
    required this.index,
    required this.sha,
    required this.message,
    required this.createdAt,
  });
  final int index;
  final CommitSha sha;
  final String message;
  final DateTime createdAt;

  /// Git prefixes the subject with the branch when saving a stash.
  String get displayName {
    final parts = RegExp(
      r'^(On |WIP on )([^:\s]+|\(no branch\)): (.+)$',
    ).firstMatch(message);
    final ref = 'stash@{$index}';
    if (parts == null || parts[3]!.trim().isEmpty) {
      return message.trim().isEmpty ? ref : '$message — $ref';
    }
    final wip = parts[1] == 'WIP on ';
    final subject = wip
        ? parts[3]!.replaceFirst(RegExp(r'^[a-f0-9]{4,64} (?=\S)'), '')
        : parts[3]!;
    return '$subject — ${wip ? 'WIP on ' : ''}${parts[2]} — $ref';
  }

  @override
  List<Object?> get props => [index, sha, message, createdAt];
}
