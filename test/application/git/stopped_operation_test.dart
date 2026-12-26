import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';

final _commit = CommitSha('c' * 40);
final _onto = CommitSha('b' * 40);

void main() {
  group('steps', () {
    List<OperationStep> steps({
      InProgressOp op = InProgressOp.rebase,
      bool waiting = false,
      bool empty = false,
      bool folds = false,
    }) => StoppedOperation(
      op: op,
      waiting: waiting,
      empty: empty,
      folds: folds,
    ).steps;

    test('a commit stopped by a conflict can be skipped', () {
      expect(steps(waiting: true), [
        OperationStep.resume,
        OperationStep.skip,
        OperationStep.abort,
      ]);
    });

    test('an empty one is skipped or committed, never continued', () {
      expect(steps(waiting: true, empty: true), [
        OperationStep.skip,
        OperationStep.commitEmpty,
        OperationStep.abort,
      ]);
    });

    test('an empty one that folds into the one before is only skipped', () {
      expect(steps(waiting: true, empty: true, folds: true), [
        OperationStep.skip,
        OperationStep.abort,
      ]);
    });

    test('there is nothing to skip at an edit stop or in a merge', () {
      for (final op in [InProgressOp.rebase, InProgressOp.merge]) {
        expect(steps(op: op, empty: true), [
          OperationStep.resume,
          OperationStep.abort,
        ]);
      }
    });
  });

  group('conflictSides', () {
    (String, String, String, String) names(
      InProgressOp op, {
      String? branch = 'main',
      String? name,
    }) {
      final (:ours, :theirs) = conflictSides(
        StoppedOperation(
          op: op,
          commit: _commit,
          subject: 'Fix it',
          onto: _onto,
          name: name,
        ),
        branch: branch,
      );
      return (ours.title, ours.detail, theirs.title, theirs.detail);
    }

    test('in a rebase theirs is the commit of the user', () {
      expect(names(InProgressOp.rebase, name: 'main', branch: null), (
        'main',
        'what your commits are rebased onto',
        'Your commit',
        'ccccccc Fix it',
      ));
      expect(names(InProgressOp.rebase, branch: null).$1, 'Commit bbbbbbb');
    });

    test('merge, cherry-pick and revert', () {
      expect(names(InProgressOp.merge, name: 'topic'), (
        'main',
        'current branch',
        'topic',
        'being merged',
      ));
      expect(names(InProgressOp.cherryPick), (
        'main',
        'current branch',
        'Picked commit',
        'ccccccc Fix it',
      ));
      expect(names(InProgressOp.revert), (
        'main',
        'current branch',
        'Reverted result',
        'without ccccccc Fix it',
      ));
      expect(names(InProgressOp.merge, branch: null).$1, 'Current commit');
    });

    test('without an operation only the markers say it', () {
      final named = conflictSides(
        null,
        labels: (ours: 'Updated upstream', theirs: 'Stashed changes'),
      );
      expect(named.ours.title, 'Updated upstream');
      expect(named.theirs.title, 'Stashed changes');
      final unnamed = conflictSides(null, labels: (ours: '', theirs: ''));
      expect(unnamed.ours.title, 'Current version');
      expect(unnamed.theirs.title, 'Incoming changes');
    });
  });

  test('describeConflict says who deleted the file', () {
    const sides = (ours: ConflictSide('main'), theirs: ConflictSide('topic'));
    expect(
      describeConflict(UnmergedKind.deletedByUs, sides),
      'Deleted in main, changed or renamed in topic.',
    );
    expect(
      describeConflict(UnmergedKind.deletedByThem, sides),
      'Deleted in topic, changed or renamed in main.',
    );
  });
}
