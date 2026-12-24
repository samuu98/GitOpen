import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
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
    this.written = const [],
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

  ReviewDraft.onLines(String path, DiffAnchor anchor, List<String> written)
    : this._(
        id: 'lines $path ${anchor.props.join(' ')}',
        path: path,
        anchor: anchor,
        written: written,
        text: TextEditingController(),
      );

  ReviewDraft.onFile(String path)
    : this._(id: 'file $path', path: path, text: TextEditingController());

  static String replyId(String threadId) => 'reply $threadId';

  final String id;
  final String path;

  /// The thread it answers, or null when it opens one.
  final String? threadId;

  /// The lines it was put on, and what they read. Null on a whole file.
  final DiffAnchor? anchor;
  final List<String> written;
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
        written: written,
        text: text,
        phase: phase,
        error: error,
        before: before,
      );

  @override
  List<Object?> get props => [id, phase, error, before];
}

/// How resolving or reopening a thread goes: under way when it has no error.
typedef ThreadChange = ({String? error});

final class ReviewDraftsState extends Equatable {
  const ReviewDraftsState({
    this.drafts = const {},
    this.changes = const {},
    this.reviewError,
  });

  final Map<String, ReviewDraft> drafts;

  /// By thread.
  final Map<String, ThreadChange> changes;

  /// Why GitHub did not take the review.
  final String? reviewError;

  Iterable<ReviewDraft> get queued =>
      drafts.values.where((draft) => draft.phase == DraftPhase.queued);

  @override
  List<Object?> get props => [drafts, changes, reviewError];
}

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

  /// As [ReviewDraft.before], for a review.
  Set<String>? _reviewBefore;

  @override
  ReviewDraftsState build() => const ReviewDraftsState();

  void _put(ReviewDraft draft) => state = ReviewDraftsState(
    drafts: {...state.drafts, draft.id: draft},
    changes: state.changes,
    reviewError: state.reviewError,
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
      );

  void _reviewFailed(String? error) => state = ReviewDraftsState(
    drafts: state.drafts,
    changes: state.changes,
    reviewError: error,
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
        _put(draft._in(DraftPhase.failed, error: '$e', before: before));
      }
      return;
    }
    await _reloadQuietly(key);
    if (ref.mounted) discard(id);
  }

  /// Sends [request] with the comments of [queued], and lets go of what it said
  /// once it is on screen. Throws when GitHub does not take it.
  Future<void> sendReview(
    SubmitReviewRequest request,
    List<ReviewDraft> queued, {
    required String token,
  }) async {
    final key = _key(token);
    final api = ref.read(gitHubApiProvider);
    _reviewFailed(null);
    try {
      final before = _reviewBefore;
      var isTaken = false;
      if (before != null && queued.isNotEmpty) {
        final threads = await _reload(key);
        isTaken = queued.every((draft) => isSent(draft, threads, before));
      }
      if (!isTaken) {
        final now = _mine(ref.read(githubReviewThreadsProvider(key)).value);
        try {
          await api.createReview(
            pull.slug,
            pull.number,
            request,
            token: token,
          );
        } on Object catch (e) {
          _reviewBefore = _isUnanswered(e) ? now : null;
          rethrow;
        }
        await _reloadQuietly(key);
      }
    } on Object catch (e) {
      if (ref.mounted) _reviewFailed('$e');
      rethrow;
    }
    _reviewBefore = null;
    if (!ref.mounted) return;
    if (summary.text.trim() == request.body) summary.clear();
    for (final draft in queued) {
      // Unless somebody went on writing it meanwhile.
      if (state.drafts[draft.id]?.phase == DraftPhase.queued) discard(draft.id);
    }
  }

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
      if (ref.mounted) _change(thread.id, (error: '$e'));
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
  String plain(String body) => body.replaceAll('\r\n', '\n').trim();
  final body = plain(draft.body);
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
            plain(comment.body) == body,
      );
}
