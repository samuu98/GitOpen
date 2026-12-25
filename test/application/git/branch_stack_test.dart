import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_stack.dart';

BranchParents _parents(Map<String, String> on, {Set<String>? branches}) =>
    BranchParents(
      {
        for (final MapEntry(:key, :value) in on.entries)
          key: RecordedParent(value),
      },
      branches: branches ?? {...on.keys, ...on.values},
    );

void main() {
  test('a stack lists every parent before its children', () {
    final parents = _parents({
      'zoom': 'api',
      'api': 'main',
      'Charts': 'api',
      'legend': 'Charts',
      'docs': 'main',
    });
    const stack = BranchStack('main', ['api', 'Charts', 'legend', 'zoom']);
    for (final name in stack.branches) {
      expect(parents.stackOf(name), stack, reason: name);
    }
    expect(parents.under('legend'), ['Charts', 'api', 'main']);
  });

  test('of the branch at the bottom, it is everything that stands on it', () {
    final parents = _parents({'b': 'a', 'a': 'main', 'docs': 'main'});
    expect(
      parents.stackOf('main'),
      const BranchStack('main', ['a', 'b', 'docs']),
    );
  });

  test('a branch alone on another one is not drawn as a stack', () {
    final parents = _parents({'b': 'a', 'a': 'main', 'docs': 'main'});
    expect(parents.stacks, [
      const BranchStack('main', ['a', 'b']),
    ]);
    expect(parents.stackOf('docs'), const BranchStack('main', ['docs']));
    expect(parents.stackOf('nothing'), isNull);
  });

  test('a parent that is gone counts as none', () {
    final parents = _parents(
      {'b': 'a', 'a': 'gone'},
      branches: {'a', 'b', 'main'},
    );
    expect(parents['a'], isNull);
    expect(parents.stackOf('b'), const BranchStack('a', ['b']));
  });

  test('a loop written by hand is cut, and what hangs on it is kept', () {
    final parents = _parents({
      'a': 'c',
      'b': 'a',
      'c': 'b',
      'self': 'self',
      'leaf': 'b',
      'next': 'leaf',
    });
    for (final name in ['a', 'b', 'c', 'self']) {
      expect(parents[name], isNull, reason: name);
    }
    expect(parents.stackOf('next'), const BranchStack('b', ['leaf', 'next']));
  });

  test('a branch stands on itself and on all that is below', () {
    final parents = _parents({'b': 'a', 'a': 'main'});
    expect(parents.standsOn('b', 'main'), isTrue);
    expect(parents.standsOn('b', 'b'), isTrue);
    expect(parents.standsOn('a', 'b'), isFalse);
  });
}
