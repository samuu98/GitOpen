import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/review_drafts.dart';

import '../../_helpers/fake_review_api.dart';

const _anchor = DiffAnchor(line: 13, side: 'RIGHT');
const _offline = GitHubApiException(GitHubApiErrorKind.network, 'No network.');

void main() {
  late FakeReviewApi api;
  late ProviderContainer container;
  late ReviewDrafts drafts;
  final threads = githubReviewThreadsProvider((
    slug: reviewSlug,
    token: reviewToken,
    number: reviewNumber,
  ));

  ReviewDraftsState state() => container.read(reviewDraftsProvider(reviewPull));
  Future<void> send(ReviewDraft draft) => drafts.send(
    draft.id,
    anchor: draft.anchor,
    commitSha: 'head',
    token: reviewToken,
  );

  setUp(() async {
    api = FakeReviewApi()..threads = [reviewThread('t1')];
    container = ProviderContainer(
      overrides: [gitHubApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    drafts = container.read(reviewDraftsProvider(reviewPull).notifier);
    // On screen, as they are while somebody writes.
    final shown = container.listen(threads, (_, _) {});
    addTearDown(shown.close);
    await container.read(threads.future);
  });

  ReviewDraft reply([String body = 'I agree']) {
    final draft = ReviewDraft.reply(reviewThread('t1'));
    drafts.open(draft);
    draft.text.text = body;
    return draft;
  }

  ReviewDraft onLine([String body = 'Why?']) {
    final draft = ReviewDraft.onLines('lib/tide.dart', _anchor, const ['x']);
    drafts.open(draft);
    draft.text.text = body;
    return draft;
  }

  test('a sent comment leaves once the threads were read again', () async {
    await send(reply());
    expect(api.sent, ['reply t1: I agree']);
    expect(api.reads, 2);
    expect(state().drafts, isEmpty);

    await send(onLine());
    expect(
      api.sent.last,
      'comment lib/tide.dart {line: 13, side: RIGHT} on head: Why?',
    );
    expect(state().drafts, isEmpty);
  });

  test('is not sent twice while it is on its way, nor empty', () async {
    await send(reply('  '));
    expect(api.sent, isEmpty);

    api.gate = Completer<void>();
    final draft = state().drafts.values.single..text.text = 'I agree';
    final first = send(draft);
    expect(state().drafts[draft.id]!.phase, DraftPhase.sending);
    await send(draft);
    api.gate!.complete();
    await first;
    expect(api.sent, ['reply t1: I agree']);
  });

  test('a refusal keeps the words, says why and is tried again', () async {
    api.sendError = const GitHubApiException(
      GitHubApiErrorKind.validation,
      'The line is not part of the diff.',
    );
    final draft = onLine();
    await send(draft);

    final failed = state().drafts[draft.id]!;
    expect(failed.phase, DraftPhase.failed);
    expect(failed.error, contains('The line is not part of the diff.'));
    expect(failed.body, 'Why?');

    api.sendError = null;
    await send(failed);
    expect(api.sent, hasLength(2));
    expect(state().drafts, isEmpty);
  });

  for (final (name, make) in [
    ('a reply', reply),
    ('a new comment', onLine),
  ]) {
    test('$name that went through without an answer is not repeated', () async {
      api
        ..sendError = _offline
        ..isTaken = true;
      final draft = make('Same words');
      await send(draft);
      expect(state().drafts[draft.id]!.phase, DraftPhase.failed);

      api.sendError = null;
      await send(state().drafts[draft.id]!);
      expect(api.sent, hasLength(1));
      expect(state().drafts, isEmpty);
    });

    test('$name that got lost is sent again', () async {
      api.sendError = _offline;
      final draft = make('Same words');
      await send(draft);

      api.sendError = null;
      await send(state().drafts[draft.id]!);
      expect(api.sent, hasLength(2));
      expect(state().drafts, isEmpty);
    });
  }

  test('the same words said before do not count as this try', () async {
    api.threads = [
      reviewThread(
        't1',
        comments: [
          reviewComment('a', 'Hm'),
          reviewComment('b', 'I agree', author: 'ada', isMine: true),
        ],
      ),
    ];
    container.invalidate(threads);
    await container.read(threads.future);

    api.sendError = _offline;
    final draft = reply();
    await send(draft);
    api.sendError = null;
    await send(state().drafts[draft.id]!);

    expect(api.sent, hasLength(2));
    expect(api.threads.single.comments, hasLength(3));
  });

  test('is done when only reading the threads again fails', () async {
    api.readError = _offline;
    await send(reply());
    expect(api.sent, hasLength(1));
    expect(state().drafts, isEmpty, reason: 'GitHub took it');
  });

  test('resolves once, a failure says why', () async {
    Future<void> resolve() => drafts.setResolved(
      api.threads.single,
      resolved: true,
      token: reviewToken,
    );
    api.gate = Completer<void>();
    final first = resolve();
    await resolve();
    api.gate!.complete();
    await first;
    expect(api.sent, ['resolve t1']);
    expect(api.threads.single.isResolved, isTrue);
    expect(state().changes, isEmpty);

    api.sendError = _offline;
    await resolve();
    expect(state().changes['t1']!.error, contains('No network.'));
  });

  test('opening again keeps what is written; empty ones give way', () {
    final draft = onLine('Kept');
    drafts.open(ReviewDraft.onLines('lib/tide.dart', _anchor, const ['x']));
    expect(state().drafts.values.single.body, 'Kept');

    drafts
      ..open(ReviewDraft.onFile('lib/tide.dart'))
      ..open(ReviewDraft.onFile('lib/forecast/wind.dart'));
    expect(state().drafts.keys, [draft.id, 'file lib/forecast/wind.dart']);
  });

  test('waits for the review, and comes back to be written', () {
    final draft = onLine();
    drafts.queue(draft.id, queued: true);
    expect(state().queued.single.body, 'Why?');
    drafts.queue(draft.id, queued: false);
    expect(state().queued, isEmpty);
    expect(state().drafts, hasLength(1));
  });
}
