import 'dart:async';

import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';

const reviewSlug = (owner: 'meridian', repo: 'station');
const reviewNumber = 7;
const reviewToken = 'secret-token';
const reviewPull = (slug: reviewSlug, number: reviewNumber);

const tidePatch = '''
@@ -8,8 +8,10 @@ class TideTable {
   final Harbour harbour;
   final List<Reading> readings;
 
-  double heightAt(DateTime time) {
-    return readings.last.height;
+  /// Between two readings the height follows a cosine.
+  double heightAt(DateTime time) {
+    final (before, after) = _around(time);
+    return _cosine(before, after, time);
   }
 
   Reading get highest =>''';

const reviewFiles = [
  PullRequestFile(
    filename: 'lib/tide.dart',
    status: 'modified',
    additions: 4,
    deletions: 2,
    changes: 6,
    patch: tidePatch,
  ),
  PullRequestFile(
    filename: 'lib/forecast/wind.dart',
    status: 'modified',
    additions: 1,
    deletions: 1,
    changes: 2,
    patch:
        '@@ -1,3 +1,3 @@\n const knot = 1.852;\n'
        '-const gust = 10;\n+const gust = 12;\n const calm = 0;',
  ),
];

ReviewThreadComment reviewComment(
  String id,
  String body, {
  String author = 'bruno',
  bool isMine = false,
  bool isPending = false,
  String diffHunk = '',
}) => ReviewThreadComment(
  id: id,
  author: author,
  body: body,
  createdAt: DateTime.utc(2026, 6, 11, 10),
  htmlUrl: 'https://github.com/meridian/station/pull/7#discussion_$id',
  diffHunk: diffHunk,
  isMine: isMine,
  isPending: isPending,
);

ReviewThread reviewThread(
  String id, {
  String path = 'lib/tide.dart',
  DiffAnchor? anchor = const DiffAnchor(line: 13, side: 'RIGHT'),
  List<ReviewThreadComment>? comments,
  bool isResolved = false,
  bool canReply = true,
  bool canResolve = true,
}) => ReviewThread(
  id: id,
  path: path,
  anchor: anchor,
  originalAnchor: anchor,
  isResolved: isResolved,
  canReply: canReply,
  canResolve: canResolve,
  comments: comments ?? [reviewComment('${id}c', 'Words of $id')],
);

/// GitHub with the threads of one pull request in memory.
class FakeReviewApi implements GitHubApi {
  List<PullRequestFile> files = reviewFiles;
  List<ReviewThread> threads = [];
  ReviewThreadsGap? gap;
  CommentsClosed? closed;

  /// What reading the threads fails with.
  Exception? readError;

  /// What the next changes fail with; with [isTaken] GitHub did them first.
  Exception? sendError;
  bool isTaken = false;

  /// Holds the changes until it completes.
  Completer<void>? gate;

  /// What was asked to change.
  final List<String> sent = [];
  int reads = 0;

  /// The reviews and comments of the account on the pull request itself.
  List<OwnPost> posts = [];
  String headSha = 'head';

  /// Goes on before the files are given.
  Future<void> Function()? onFiles;

  Future<void> _change(String what, void Function() change) async {
    sent.add(what);
    await gate?.future;
    if (sendError == null || isTaken) change();
    if (sendError case final error?) throw error;
  }

  void _replace(String id, ReviewThread Function(ReviewThread) by) =>
      threads = [for (final t in threads) t.id == id ? by(t) : t];

  @override
  Future<List<PullRequestFile>> listPullRequestFiles(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    await onFiles?.call();
    return files;
  }

  @override
  Future<ReviewThreads> listReviewThreads(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    reads++;
    if (readError case final error?) throw error;
    return ReviewThreads(threads, gap: gap, closed: closed);
  }

  @override
  Future<List<OwnPost>> listOwnPosts(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    if (readError case final error?) throw error;
    return posts;
  }

  @override
  Future<PullRequestDetail> getPullRequest(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => PullRequestDetail(
    number: number,
    nodeId: 'PR_7',
    title: 'Follow the tide',
    body: '',
    author: 'ada',
    state: 'open',
    isDraft: false,
    mergeable: true,
    mergeStateStatus: 'clean',
    baseRef: 'main',
    headRef: 'feature/tide-curve',
    headSha: headSha,
    htmlUrl: 'https://github.com/meridian/station/pull/7',
    createdAt: DateTime.utc(2026, 6, 11),
    updatedAt: DateTime.utc(2026, 6, 11),
  );

  @override
  Future<PullRequestReview> createReview(
    RepoSlug slug,
    int number,
    SubmitReviewRequest request, {
    required String token,
  }) async {
    await _change(
      'review ${request.event} on ${request.commitSha}: ${request.body} '
      '${[for (final c in request.comments) c.body]}',
      () {
        posts = [
          ...posts,
          OwnPost(
            id: 'p${sent.length}',
            body: request.body,
            state: switch (request.event) {
              'APPROVE' => 'APPROVED',
              'REQUEST_CHANGES' => 'CHANGES_REQUESTED',
              _ => 'COMMENTED',
            },
          ),
        ];
        threads = [
          ...threads,
          for (final (i, c) in request.comments.indexed)
            ReviewThread(
              id: 'r${sent.length}_$i',
              path: c.path,
              anchor: c.anchor,
              comments: [
                reviewComment(
                  'r${sent.length}_${i}c',
                  c.body,
                  author: 'ada',
                  isMine: true,
                ),
              ],
            ),
        ];
      },
    );
    return PullRequestReview(
      id: sent.length,
      user: 'ada',
      state: request.event,
      body: request.body,
      submittedAt: DateTime.utc(2026, 6, 11),
      htmlUrl: '',
    );
  }

  @override
  Future<IssueCommentInfo> createIssueComment(
    RepoSlug slug,
    int number,
    String body, {
    required String token,
  }) async {
    await _change(
      'say $body',
      () => posts = [...posts, OwnPost(id: 'p${sent.length}', body: body)],
    );
    return IssueCommentInfo(
      id: sent.length,
      user: 'ada',
      body: body,
      createdAt: DateTime.utc(2026, 6, 11),
      updatedAt: DateTime.utc(2026, 6, 11),
      htmlUrl: '',
    );
  }

  @override
  Future<void> replyToReviewThread(
    String threadId,
    String body, {
    required String token,
  }) => _change(
    'reply $threadId: $body',
    () => _replace(
      threadId,
      (t) => ReviewThread(
        id: t.id,
        path: t.path,
        anchor: t.anchor,
        originalAnchor: t.originalAnchor,
        comments: [
          ...t.comments,
          reviewComment('r${sent.length}', body, author: 'ada', isMine: true),
        ],
      ),
    ),
  );

  @override
  Future<void> setReviewThreadResolved(
    String threadId, {
    required bool resolved,
    required String token,
  }) => _change(
    '${resolved ? 'resolve' : 'reopen'} $threadId',
    () => _replace(
      threadId,
      (t) => ReviewThread(
        id: t.id,
        path: t.path,
        anchor: t.anchor,
        originalAnchor: t.originalAnchor,
        comments: t.comments,
        isResolved: resolved,
        resolvedBy: resolved ? 'ada' : null,
      ),
    ),
  );

  @override
  Future<void> createReviewComment(
    RepoSlug slug,
    int number,
    String body, {
    required String commitSha,
    required String path,
    required DiffAnchor? anchor,
    required String token,
  }) => _change(
    'comment $path ${anchor?.toJson()} on $commitSha: $body',
    () => threads = [
      ...threads,
      ReviewThread(
        id: 'n${sent.length}',
        path: path,
        anchor: anchor,
        originalAnchor: anchor,
        isOnFile: anchor == null,
        comments: [
          reviewComment('n${sent.length}c', body, author: 'ada', isMine: true),
        ],
      ),
    ],
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('${invocation.memberName} is not faked');
}
