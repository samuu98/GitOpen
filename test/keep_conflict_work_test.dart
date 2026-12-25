import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/conflict_draft_store.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';

const _repo = RepoLocation(RepoId('t'), 'unused', 'test');

final class _Store implements ConflictDraftStore {
  final kept = <String, KeptDraft?>{};

  /// What the disk is waited for.
  Future<void>? disk;

  @override
  Future<({String? versions, KeptDraft? draft})> read(
    RepoLocation repo,
    String path,
  ) async => (versions: 'same', draft: kept[path]);

  @override
  Future<void> write(
    RepoLocation repo,
    String path,
    String versions,
    KeptDraft? draft,
  ) async {
    await disk;
    kept[path] = draft;
  }

  @override
  Future<void> clear(RepoLocation repo) async => kept.clear();
}

void main() {
  late _Store store;
  late ProviderContainer container;

  setUp(() {
    store = _Store();
    container = ProviderContainer(
      overrides: [conflictDraftStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
  });

  /// Types [line] in the conflict of the file at [path].
  Future<void> type(String path, String line) async {
    final drafts = container.read(conflictDraftsProvider);
    await drafts.restore(_repo, path, null);
    final bytes = utf8.encode(
      '<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> feature\n',
    );
    final draft = ConflictDraft(
      bytes: bytes,
      text: ConflictText.decode(bytes),
      markerSize: 7,
    );
    drafts.keep(_repo, path, draft);
    draft.replace(draft.conflicts.single, 0, 0, ['$line\n']);
  }

  List<String>? typedIn(String path) => store.kept[path]?.typed.values.single;

  testWidgets('what was just typed is written before the window closes', (
    tester,
  ) async {
    await type('a.txt', 'one');
    await type('b.txt', 'two');
    await keepConflictWork(container);
    expect(typedIn('a.txt'), ['one\n']);
    expect(typedIn('b.txt'), ['two\n']);
  });

  testWidgets('a write under way is waited for, for a second at most', (
    tester,
  ) async {
    final disk = Completer<void>();
    store.disk = disk.future;
    await type('a.txt', 'one');
    await tester.pump(const Duration(milliseconds: 400));

    var closes = false;
    unawaited(keepConflictWork(container).then((_) => closes = true));
    await tester.pump(const Duration(milliseconds: 900));
    expect(closes, isFalse);
    await tester.pump(const Duration(milliseconds: 100));
    expect(closes, isTrue);

    closes = false;
    unawaited(keepConflictWork(container).then((_) => closes = true));
    disk.complete();
    await tester.pump();
    expect(closes, isTrue);
    expect(typedIn('a.txt'), ['one\n']);
  });

  testWidgets('what waits is written when the provider goes', (tester) async {
    await type('a.txt', 'one');
    container.dispose();
    await tester.pump();
    expect(typedIn('a.txt'), ['one\n']);
  });

  testWidgets('what is forgotten is not written again', (tester) async {
    await type('a.txt', 'one');
    container.read(conflictDraftsProvider).forget(_repo, 'a.txt');
    await keepConflictWork(container);
    expect(store.kept, isEmpty);
  });
}
