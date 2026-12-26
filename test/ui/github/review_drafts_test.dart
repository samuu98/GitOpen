import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/review_drafts.dart';

import '../../_helpers/fake_review_api.dart';

const _anchor = DiffAnchor(line: 13, side: 'RIGHT');
final _diff = parseGitHubPatch(tidePatch);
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
    final draft = ReviewDraft.onLines('lib/tide.dart', _anchor, _diff);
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

  /// Sends the review with what is queued, as the drawer does.
  Future<Object?> review(String event, [String body = '']) async {
    drafts.summary.text = body;
    final queued = state().queued.toList();
    try {
      await drafts.sendReview(
        SubmitReviewRequest(
          event: event,
          body: body,
          comments: [
            for (final draft in queued)
              DraftReviewComment(
                path: draft.path,
                body: draft.body,
                anchor: draft.anchor!,
              ),
          ],
          commitSha: 'head',
        ),
        queued,
        token: reviewToken,
      );
      return null;
    } on Object catch (e) {
      return e;
    }
  }

  void queueLine(int line, String body) {
    final draft = ReviewDraft.onLines(
      'lib/tide.dart',
      DiffAnchor(line: line, side: 'RIGHT'),
      _diff,
    );
    drafts.open(draft);
    draft.text.text = body;
    drafts.queue(draft.id, queued: true);
  }

  group('after a review that went through without an answer', () {
    /// The next try gets no answer, and GitHub took it.
    Future<void> unanswered(String event, [String body = '']) async {
      api
        ..sendError = _offline
        ..isTaken = true;
      expect(await review(event, body), _offline);
      expect(state().reviewError, contains('No network.'));
      api.sendError = null;
    }

    for (final (event, body) in [
      ('APPROVE', ''),
      ('APPROVE', 'Good work'),
      ('COMMENT', 'Good work'),
      ('REQUEST_CHANGES', 'Not yet'),
    ]) {
      test('the same $event "$body" is not sent again', () async {
        await unanswered(event, body);
        expect(await review(event, body), isNull);
        expect(api.sent, hasLength(1));
        expect(drafts.summary.text, isEmpty);
        expect(state().reviewError, isNull);
      });
    }

    test('an approval is sent, without what was already said', () async {
      queueLine(13, 'Why?');
      await unanswered('COMMENT', 'Nearly');
      expect(await review('APPROVE', 'Nearly'), isNull);
      expect(api.sent, [
        'review COMMENT on head: Nearly [Why?]',
        'review APPROVE on head:  []',
      ]);
      expect(api.posts.last.state, 'APPROVED');
      expect(state().drafts, isEmpty);
    });

    test('an approval follows comments sent without a summary', () async {
      queueLine(13, 'Why?');
      await unanswered('COMMENT');
      expect(await review('APPROVE'), isNull);
      expect(api.sent.last, 'review APPROVE on head:  []');
    });

    test('another summary and a new comment are sent alone', () async {
      queueLine(13, 'Why?');
      await unanswered('COMMENT', 'Nearly');
      queueLine(14, 'And this?');
      expect(await review('COMMENT', 'One more'), isNull);
      expect(api.sent.last, 'review COMMENT on head: One more [And this?]');
      expect(state().drafts, isEmpty);
    });

    test('what cannot go without words asks for others', () async {
      await unanswered('COMMENT', 'Not yet');
      final error = await review('REQUEST_CHANGES', 'Not yet');
      expect('$error', contains('did reach GitHub'));
      expect(state().reviewError, '$error');
      expect(api.sent, hasLength(1));

      expect(await review('REQUEST_CHANGES', 'The curve jumps'), isNull);
      expect(
        api.sent.last,
        'review REQUEST_CHANGES on head: The curve jumps []',
      );
    });

    test('its comment is not sent alone either', () async {
      queueLine(13, 'Why?');
      await unanswered('COMMENT');
      final id = state().queued.single.id;
      drafts.queue(id, queued: false);
      await send(state().drafts[id]!);
      expect(api.sent, hasLength(1));
      expect(state().drafts, isEmpty);
    });

    test('nothing is sent while GitHub cannot say what it took', () async {
      await unanswered('APPROVE');
      api.readError = _offline;
      expect(await review('APPROVE'), _offline);
      expect(api.sent, hasLength(1));
      api.readError = null;
      expect(await review('APPROVE'), isNull);
      expect(api.sent, hasLength(1));
    });
  });

  test('a review that got lost is sent again, whole', () async {
    // The same words, said before.
    api.posts = [
      const OwnPost(id: 'old', body: 'Good work', state: 'APPROVED'),
    ];
    queueLine(13, 'Why?');
    api.sendError = _offline;
    expect(await review('APPROVE', 'Good work'), _offline);
    api.sendError = null;
    expect(await review('APPROVE', 'Good work'), isNull);
    expect(api.sent, [
      for (var i = 0; i < 2; i++) 'review APPROVE on head: Good work [Why?]',
    ]);
    expect(state().drafts, isEmpty);
  });

  test('a line comment that went through alone is not in the review', () async {
    api
      ..sendError = _offline
      ..isTaken = true;
    final draft = onLine();
    await send(draft);
    api.sendError = null;
    drafts.queue(draft.id, queued: true);
    expect(await review('APPROVE'), isNull);
    expect(api.sent.last, 'review APPROVE on head:  []');
    expect(state().drafts, isEmpty);
  });

  group('a comment on the pull request', () {
    Future<Object?> say(String body) async {
      drafts.conversation.text = body;
      try {
        await drafts.sendComment(token: reviewToken);
        return null;
      } on Object catch (e) {
        return e;
      }
    }

    for (final isTaken in [true, false]) {
      test('without an answer, ${isTaken ? 'taken' : 'lost'}', () async {
        api
          ..posts = [const OwnPost(id: 'old', body: 'Hello')]
          ..sendError = _offline
          ..isTaken = isTaken;
        expect(await say('Hello'), _offline);
        expect(drafts.conversation.text, 'Hello');
        api.sendError = null;
        expect(await say('Hello'), isNull);
        expect(api.sent, hasLength(isTaken ? 1 : 2));
        expect(api.posts, hasLength(2));
        expect(drafts.conversation.text, isEmpty);

        // Said again on purpose.
        expect(await say('Hello'), isNull);
        expect(api.posts, hasLength(3));
      });
    }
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
    drafts.open(ReviewDraft.onLines('lib/tide.dart', _anchor, _diff));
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
