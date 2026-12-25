import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/ui/github/github_providers.dart';

typedef PullRequestId = ({RepoSlug slug, int number});

enum DraftPhase {
  writing,

  /// Waits for the review it is part of.
  queued,
  sending,

  /// GitHub did not take it: [ReviewDraft.error] says why.
  failed,
}

/// A comment being written: an answer to a thread, or a new one on some lines
/// or on a whole file.
final class ReviewDraft extends Equatable {
  const ReviewDraft._({
    required this.id,
    required this.path,
    required this.text,
    this.threadId,
    this.anchor,
    this.diff = const [],
    this.phase = DraftPhase.writing,
    this.error,
    this.before,
  });

  ReviewDraft.reply(ReviewThread thread)
    : this._(
        id: replyId(thread.id),
        path: thread.path,
        threadId: thread.id,
        text: TextEditingController(),
      );

  ReviewDraft.onLines(String path, DiffAnchor anchor, List<DiffHunk> diff)
    : this._(
        id: 'lines $path ${anchor.props.join(' ')}',
        path: path,
        anchor: anchor,
        diff: diff,
        text: TextEditingController(),
      );

  ReviewDraft.onFile(String path)
    : this._(id: 'file $path', path: path, text: TextEditingController());

  static String replyId(String threadId) => 'reply $threadId';

  final String id;
  final String path;

  /// The thread it answers, or null when it opens one.
  final String? threadId;

  /// The lines it was put on, and the [diff] they were in. Null on a whole
  /// file.
  final DiffAnchor? anchor;
  final List<DiffHunk> diff;
  final TextEditingController text;
  final DraftPhase phase;
  final String? error;

  /// The comments of the account at a try GitHub never answered: that try may
  /// have gone through. Null when there was none.
  final Set<String>? before;

  String get body => text.text.trim();

  ReviewDraft _in(DraftPhase phase, {String? error, Set<String>? before}) =>
      ReviewDraft._(
        id: id,
        path: path,
        threadId: threadId,
        anchor: anchor,
        diff: diff,
        text: text,
        phase: phase,
        error: error,
        before: before,
      );

  @override
  List<Object?> get props => [id, phase, error, before];
}

/// A review or a comment on the pull request itself that GitHub never answered
/// for: it may have gone through.
final class _Try {
  _Try(this.body, this.before, {this.state, this.commitSha});

  final String body;

  /// The posts of the account before it.
  final Set<String> before;

  /// What GitHub calls a review like it. Null for a comment.
  final String? state;
  final String? commitSha;

  bool isIn(List<OwnPost> posts) =>
      // An answer to a thread is such a review too, so it proves nothing.
      !(state == 'COMMENTED' && body.isEmpty) &&
      posts.any(
        (post) =>
            post.state == state &&
            !before.contains(post.id) &&
            _plain(post.body) == _plain(body),
      );
}

String _plain(String body) => body.replaceAll('\r\n', '\n').trim();

/// What a review said of the code at a commit.
typedef ReviewVerdict = ({bool approved, String commitSha});

/// How resolving or reopening a thread goes: under way when it has no error.
typedef ThreadChange = ({String? error});

final class ReviewDraftsState extends Equatable {
  const ReviewDraftsState({
    this.drafts = const {},
    this.changes = const {},
    this.reviewError,
    this.verdicts = const {},
  });

  final Map<String, ReviewDraft> drafts;

  /// By thread.
  final Map<String, ThreadChange> changes;

  /// Why GitHub did not take the review.
  final String? reviewError;

  /// The last one GitHub took from here of each account, by its token.
  final Map<String, ReviewVerdict> verdicts;

  Iterable<ReviewDraft> get queued =>
      drafts.values.where((draft) => draft.phase == DraftPhase.queued);

  @override
  List<Object?> get props => [drafts, changes, reviewError, verdicts];
}

enum PullRequestPart { change, comment }

/// Why GitHub did not take the last change of a pull request, or the last
/// comment on it. Kept until it takes one, also while another is on screen.
final pullRequestErrorProvider =
    StateProvider.family<String?, ({PullRequestId pull, PullRequestPart part})>(
      (_, _) => null,
    );

/// What the person is writing in a pull request, until the app closes.
final reviewDraftsProvider =
    NotifierProvider.family<ReviewDrafts, ReviewDraftsState, PullRequestId>(
      ReviewDrafts.new,
    );

class ReviewDrafts extends Notifier<ReviewDraftsState> {
  ReviewDrafts(this.pull);

  final PullRequestId pull;

  /// The words of the review, and a comment on the pull request itself.
  final TextEditingController summary = TextEditingController();
  final TextEditingController conversation = TextEditingController();

  /// Until one is known to have gone through.
  final List<_Try> _reviews = [];
  final List<_Try> _comments = [];

  @override
  ReviewDraftsState build() => const ReviewDraftsState();

  void _put(ReviewDraft draft) => state = ReviewDraftsState(
    drafts: {...state.drafts, draft.id: draft},
    changes: state.changes,
    reviewError: state.reviewError,
    verdicts: state.verdicts,
  );

  void _change(String threadId, ThreadChange? change) =>
      state = ReviewDraftsState(
        drafts: state.drafts,
        changes: {
          for (final MapEntry(:key, :value) in state.changes.entries)
            if (key != threadId) key: value,
          threadId: ?change,
        },
        reviewError: state.reviewError,
        verdicts: state.verdicts,
      );

  void _reviewFailed(String? error) => state = ReviewDraftsState(
    drafts: state.drafts,
    changes: state.changes,
    reviewError: error,
    verdicts: state.verdicts,
  );

  /// Begins [draft], unless there is one in its place. A new comment left
  /// without a word gives way to the next.
  void open(ReviewDraft draft) {
    if (state.drafts.containsKey(draft.id)) return;
    for (final other in state.drafts.values) {
      if (draft.threadId == null &&
          other.threadId == null &&
          other.body.isEmpty) {
        discard(other.id);
      }
    }
    _put(draft);
  }

  void discard(String id) => state = ReviewDraftsState(
    drafts: {
      for (final MapEntry(:key, :value) in state.drafts.entries)
        if (key != id) key: value,
    },
    changes: state.changes,
    reviewError: state.reviewError,
    verdicts: state.verdicts,
  );

  /// Leaves [id] to the review, or takes it back to go on writing.
  void queue(String id, {required bool queued}) {
    final draft = state.drafts[id];
    if (draft == null || draft.phase == DraftPhase.sending) return;
    if (queued && draft.body.isEmpty) return;
    _put(
      draft._in(
        queued ? DraftPhase.queued : DraftPhase.writing,
        before: draft.before,
      ),
    );
  }

  /// Sends [id], to stand on [anchor] in the diff of [commitSha]. It goes away
  /// once its comment is on screen; a failure keeps it and says why.
  Future<void> send(
    String id, {
    required DiffAnchor? anchor,
    required String commitSha,
    required String token,
  }) async {
    final draft = state.drafts[id];
    if (draft == null || draft.phase == DraftPhase.sending) return;
    final body = draft.body;
    if (body.isEmpty) return;
    final key = _key(token);
    final api = ref.read(gitHubApiProvider);
    var before = draft.before;
    _put(draft._in(DraftPhase.sending, before: before));
    try {
      if (before != null && isSent(draft, await _reload(key), before)) {
        return discard(id);
      }
      before = null;
      final now = _mine(ref.read(githubReviewThreadsProvider(key)).value);
      try {
        await (draft.threadId == null
            ? api.createReviewComment(
                pull.slug,
                pull.number,
                body,
                commitSha: commitSha,
                path: draft.path,
                anchor: anchor,
                token: token,
              )
            : api.replyToReviewThread(draft.threadId!, body, token: token));
      } on Object catch (e) {
        if (_isUnanswered(e)) before = now;
        rethrow;
      }
    } on Object catch (e) {
      if (ref.mounted) {
        _put(
          draft._in(DraftPhase.failed, error: errorSentence(e), before: before),
        );
      }
      return;
    }
    await _reloadQuietly(key);
    if (ref.mounted) discard(id);
  }

  /// Sends [request], whose comments are those of [queued] in their order, and
  /// lets go of what it said once it is on screen. What an earlier try without
  /// an answer brought to GitHub is not sent again. Throws when GitHub does not
  /// take it.
  Future<void> sendReview(
    SubmitReviewRequest request,
    List<ReviewDraft> queued, {
    required String token,
  }) async {
    final key = _key(token);
    _reviewFailed(null);
    try {
      final posts = await _posts(token);
      final threads = queued.isEmpty ? null : await _reload(key);
      final unsent = <(ReviewDraft, DraftReviewComment)>[];
      for (final (i, draft) in queued.indexed) {
        final before = draft.before;
        if (before != null && isSent(draft, threads!, before)) {
          _letGo(draft.id);
        } else {
          unsent.add((draft, request.comments[i]));
        }
      }
      if (_missing(request, posts, [for (final (_, c) in unsent) c])
          case final missing?) {
        await _createReview(missing, posts, _mine(threads), [
          for (final (draft, _) in unsent) draft.id,
        ], token: token);
        await _reloadQuietly(key);
      }
      if (!ref.mounted) return;
      _reviews.clear();
      if (summary.text.trim() == request.body) summary.clear();
      for (final (draft, _) in unsent) {
        _letGo(draft.id);
      }
      // A comment leaves the last word as it was.
      if (request.event == 'COMMENT') return;
      state = ReviewDraftsState(
        drafts: state.drafts,
        changes: state.changes,
        verdicts: {
          ...state.verdicts,
          token: (
            approved: request.event == 'APPROVE',
            commitSha: request.commitSha,
          ),
        },
      );
    } on Object catch (e) {
      if (ref.mounted) _reviewFailed(errorSentence(e));
      rethrow;
    }
  }

  /// Discards a queued draft, unless somebody went on writing it meanwhile.
  void _letGo(String id) {
    if (state.drafts[id]?.phase == DraftPhase.queued) discard(id);
  }

  /// What of [request] is not on GitHub yet, with the [comments] left to send.
  /// Null when nothing is.
  SubmitReviewRequest? _missing(
    SubmitReviewRequest request,
    List<OwnPost> posts,
    List<DraftReviewComment> comments,
  ) {
    final taken = _reviews.where((review) => review.isIn(posts)).toList();
    final isSaid =
        request.body.isNotEmpty &&
        taken.any((review) => _plain(review.body) == _plain(request.body));
    final isThere = taken.any(
      (review) =>
          review.state == _stateOf(request.event) &&
          _plain(review.body) == _plain(request.body) &&
          // An approval is of the code it was given for.
          (request.event != 'APPROVE' || review.commitSha == request.commitSha),
    );
    final missing = SubmitReviewRequest(
      event: isThere ? 'COMMENT' : request.event,
      body: isSaid ? '' : request.body,
      comments: comments,
      commitSha: request.commitSha,
    );
    if (missing.body.isNotEmpty || missing.event == 'APPROVE') return missing;
    if (missing.event == 'COMMENT' && comments.isNotEmpty) return missing;
    if (!isSaid || isThere) return null;
    throw const GitHubApiException(
      GitHubApiErrorKind.validation,
      'The review before this one did reach GitHub, with the same words. '
      'Write what this one adds.',
    );
  }

  Future<void> _createReview(
    SubmitReviewRequest request,
    List<OwnPost> posts,
    Set<String> threadsBefore,
    List<String> drafts, {
    required String token,
  }) async {
    try {
      await ref
          .read(gitHubApiProvider)
          .createReview(pull.slug, pull.number, request, token: token);
    } on Object catch (e) {
      if (_isUnanswered(e) && ref.mounted) {
        _reviews.add(
          _Try(
            request.body,
            {for (final post in posts) post.id},
            state: _stateOf(request.event),
            commitSha: request.commitSha,
          ),
        );
        for (final id in drafts) {
          if (state.drafts[id] case final draft?) {
            _put(
              draft._in(draft.phase, error: draft.error, before: threadsBefore),
            );
          }
        }
      }
      rethrow;
    }
  }

  static String _stateOf(String event) => switch (event) {
    'APPROVE' => 'APPROVED',
    'REQUEST_CHANGES' => 'CHANGES_REQUESTED',
    _ => 'COMMENTED',
  };

  /// Puts [conversation] on the pull request itself, unless an earlier try
  /// without an answer did.
  Future<void> sendComment({required String token}) async {
    final body = conversation.text.trim();
    final posts = await _posts(token);
    if (!_comments.any(
      (comment) => _plain(comment.body) == _plain(body) && comment.isIn(posts),
    )) {
      try {
        await ref
            .read(gitHubApiProvider)
            .createIssueComment(pull.slug, pull.number, body, token: token);
      } on Object catch (e) {
        if (_isUnanswered(e)) {
          _comments.add(_Try(body, {for (final post in posts) post.id}));
        }
        rethrow;
      }
    }
    _comments.clear();
    if (conversation.text.trim() == body) conversation.clear();
  }

  Future<List<OwnPost>> _posts(String token) => ref
      .read(gitHubApiProvider)
      .listOwnPosts(pull.slug, pull.number, token: token);

  Future<void> setResolved(
    ReviewThread thread, {
    required bool resolved,
    required String token,
  }) async {
    if (state.changes[thread.id] case (error: null)) return;
    _change(thread.id, (error: null));
    try {
      await ref
          .read(gitHubApiProvider)
          .setReviewThreadResolved(thread.id, resolved: resolved, token: token);
    } on Object catch (e) {
      if (ref.mounted) _change(thread.id, (error: errorSentence(e)));
      return;
    }
    await _reloadQuietly(_key(token));
    if (ref.mounted) _change(thread.id, null);
  }

  GitHubPrKey _key(String token) =>
      (slug: pull.slug, token: token, number: pull.number);

  /// Reads the threads again, also when nothing shows them any more.
  Future<ReviewThreads> _reload(GitHubPrKey key) async {
    final threads = githubReviewThreadsProvider(key);
    final hold = ref.listen(threads, (_, _) {});
    try {
      ref.invalidate(threads);
      return await ref.read(threads.future);
    } finally {
      hold.close();
    }
  }

  /// After a change GitHub took: when the threads do not load, their view says
  /// so, and the change is not to be sent again.
  Future<void> _reloadQuietly(GitHubPrKey key) async {
    try {
      await _reload(key);
    } on Object {
      return;
    }
  }

  static bool _isUnanswered(Object error) =>
      error is! GitHubApiException || error.kind == GitHubApiErrorKind.network;

  static Set<String> _mine(ReviewThreads? threads) => {
    for (final thread in threads?.threads ?? const <ReviewThread>[])
      for (final comment in thread.comments)
        if (comment.isMine) comment.id,
  };
}

/// Whether [threads] hold the comment of [draft], which was not among those
/// of the account [before].
bool isSent(ReviewDraft draft, ReviewThreads threads, Set<String> before) {
  final body = _plain(draft.body);
  return threads.threads
      .where(
        (thread) => draft.threadId == null
            ? thread.path == draft.path
            : thread.id == draft.threadId,
      )
      .expand(
        (thread) =>
            draft.threadId == null ? thread.comments.take(1) : thread.comments,
      )
      .any(
        (comment) =>
            comment.isMine &&
            !before.contains(comment.id) &&
            _plain(comment.body) == body,
      );
}
