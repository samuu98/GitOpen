import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';

RebaseTodoEntry e(String sha, RebaseTodoAction a, [String? msg]) =>
    RebaseTodoEntry(CommitSha(sha * 8), a, message: msg);

void main() {
  group('validateRebasePlan', () {
    test('null for a plain pick plan', () {
      expect(
        validateRebasePlan([
          e('a', RebaseTodoAction.pick),
          e('b', RebaseTodoAction.squash),
        ]),
        isNull,
      );
    });

    test('rejects an empty plan and an all-drop plan', () {
      expect(validateRebasePlan(const []), isNotNull);
      expect(
        validateRebasePlan([e('a', RebaseTodoAction.drop)]),
        isNotNull,
      );
    });

    test('rejects squash/fixup as the first kept commit', () {
      expect(
        validateRebasePlan([
          e('a', RebaseTodoAction.squash),
          e('b', RebaseTodoAction.pick),
        ]),
        contains('fold'),
      );
      expect(
        validateRebasePlan([
          e('a', RebaseTodoAction.drop),
          e('b', RebaseTodoAction.fixup),
        ]),
        contains('fold'),
      );
    });

    test('rejects two different messages for commits that fold together', () {
      expect(
        validateRebasePlan([
          e('a', RebaseTodoAction.pick),
          e('b', RebaseTodoAction.squash, 'one'),
          e('c', RebaseTodoAction.drop, 'ignored'),
          e('d', RebaseTodoAction.squash, 'two'),
        ]),
        contains('only one message'),
      );
      expect(
        validateRebasePlan([
          e('a', RebaseTodoAction.reword, 'one'),
          e('b', RebaseTodoAction.squash, 'two'),
        ]),
        contains('only one message'),
      );
      expect(
        validateRebasePlan([
          e('a', RebaseTodoAction.pick),
          e('b', RebaseTodoAction.squash, 'one'),
          e('c', RebaseTodoAction.reword, 'two'),
        ]),
        isNull,
      );
    });
  });

  group('plannedMessages', () {
    /// Each as `commit text folds`.
    List<String> planned(List<RebaseTodoEntry> plan) => [
      for (final PlannedMessage(:commit, :text, :folds) in plannedMessages(
        plan,
      ))
        '${commit.value[0]} $text ${folds.map((f) => f.value[0]).join()}',
    ];

    test('nothing for a plan without a typed message', () {
      expect(
        planned([
          e('a', RebaseTodoAction.reword),
          e('b', RebaseTodoAction.squash),
          e('c', RebaseTodoAction.fixup),
          e('d', RebaseTodoAction.drop),
        ]),
        isEmpty,
      );
    });

    test('a reword is keyed by its commit', () {
      expect(
        planned([
          e('a', RebaseTodoAction.reword, 'new a'),
          e('b', RebaseTodoAction.pick),
          e('c', RebaseTodoAction.reword, 'new c'),
        ]),
        ['a new a ', 'c new c '],
      );
    });

    test('a squash message covers the whole group, across a drop', () {
      expect(
        planned([
          e('a', RebaseTodoAction.pick),
          e('b', RebaseTodoAction.squash),
          e('c', RebaseTodoAction.drop),
          e('d', RebaseTodoAction.squash, 'combined'),
          e('e', RebaseTodoAction.fixup),
          e('f', RebaseTodoAction.pick),
        ]),
        ['d combined bde'],
      );
    });
  });
}
