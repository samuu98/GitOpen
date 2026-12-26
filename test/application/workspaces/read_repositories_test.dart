import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Answers when the test says so.
class _SlowReader implements RepoGlanceReader {
  final Map<String, Completer<void>> running = {};
  final List<String> stopped = [];

  @override
  Future<RepoGlance> read(RepoLocation repo, {Future<void>? cancel}) async {
    final name = repo.displayName;
    final answer = running[name] = Completer<void>();
    unawaited(cancel!.then((_) => stopped.add(name)));
    await answer.future;
    running.remove(name);
    return RepoSeen(repo);
  }

  @override
  Future<bool> hasRemote(RepoLocation repo) async => true;
}

void main() {
  RepoLocation repo(String name) => RepoLocation(RepoId(name), '/$name', name);
  final repos = [for (final name in 'abcdef'.split('')) repo(name)];

  test('reads four at a time, over all the calls', () async {
    final reader = _SlowReader();
    final read = ReadRepositories(reader);
    final answered = <String>[];
    read(repos).listen((glance) => answered.add(glance.repo.displayName));
    read([repo('g')]).listen((glance) => answered.add(glance.repo.displayName));
    await pumpEventQueue();
    expect(reader.running.keys, ['a', 'b', 'c', 'd']);

    reader.running['c']!.complete();
    await pumpEventQueue();
    expect(answered, ['c']);
    expect(reader.running.keys, ['a', 'b', 'd', 'e']);

    while (reader.running.isNotEmpty) {
      reader.running.values.first.complete();
      await pumpEventQueue();
    }
    expect(answered.toSet(), {'a', 'b', 'c', 'd', 'e', 'f', 'g'});
  });

  test('ends after the last answer, also with nothing to read', () async {
    final reader = _SlowReader();
    final read = ReadRepositories(reader);
    expect(await read(const []).toList(), isEmpty);
    final all = read([repo('a')]).toList();
    await pumpEventQueue();
    reader.running['a']!.complete();
    expect(await all, hasLength(1));
  });

  test('cancelling stops what runs and drops the rest', () async {
    final reader = _SlowReader();
    final read = ReadRepositories(reader);
    final first = read(repos).listen((_) => fail('nobody listens any more'));
    await pumpEventQueue();
    await first.cancel();
    expect(reader.stopped.toSet(), {'a', 'b', 'c', 'd'});

    read([repo('g')]).listen((_) {});
    await pumpEventQueue();
    expect(reader.running.keys, contains('g'));
    expect(reader.running.keys, isNot(contains('e')));
  });
}
