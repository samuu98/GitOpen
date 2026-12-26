import 'package:gitopen/domain/commits/commit_sha.dart';

/// Git's current bisect bounds and the commit to test.
final class BisectState {
  const BisectState({
    required this.candidate,
    required this.subject,
    required this.good,
    required this.bad,
    required this.stepsLeft,
    this.firstBad,
  });

  final CommitSha candidate;

  /// The title of [firstBad], or of [candidate] while it is not found.
  final String subject;
  final List<CommitSha> good;
  final CommitSha bad;
  final int stepsLeft;
  final CommitSha? firstBad;
}
