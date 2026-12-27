import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:http/http.dart' as http;

/// GitHub REST v3 implementation of [GitHubApi]. The [http.Client] is
/// injectable so tests drive it with `MockClient` (same pattern as the
/// device-flow poller).
final class GitHubRestApi implements GitHubApi {
  GitHubRestApi({
    http.Client? client,
    this.baseUrl = 'https://api.github.com',
    this.requestTimeout = const Duration(seconds: 30),
    this.logTimeout = const Duration(minutes: 2),
    this.maxLogBytes = 16 * 1024 * 1024,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final Duration requestTimeout;

  /// The most a job log may take, up to its last byte.
  final Duration logTimeout;

  /// How much of the end of a job log is kept.
  final int maxLogBytes;

  @override
  Future<List<PullRequestInfo>> listPullRequests(
    RepoSlug slug, {
    required String token,
  }) async {
    final body = await _getListPages(
      '/repos/${slug.owner}/${slug.repo}/pulls',
      token,
      query: {'state': 'open'},
    );
    return [
      for (final pr in body) _parsePullRequest(pr as Map<String, dynamic>),
    ];
  }

  @override
  Future<List<WorkflowRunInfo>> listWorkflowRuns(
    RepoSlug slug, {
    required String token,
    String? branch,
  }) async {
    final query = {'per_page': '30'};
    if (branch != null) {
      query['branch'] = branch;
    }
    final body = await _get(
      '/repos/${slug.owner}/${slug.repo}/actions/runs',
      token,
      query: query,
    );
    final runs = (body as Map<String, dynamic>)['workflow_runs'];
    return [
      for (final run in (runs as List<dynamic>? ?? const []))
        _parseRun(run as Map<String, dynamic>),
    ];
  }

  @override
  Future<List<WorkflowJob>> listWorkflowJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async {
    final jobs = await _getMapListPages(
      '${_repoPath(slug)}/actions/runs/$runId/jobs',
      token,
      key: 'jobs',
    );
    return [
      for (final job in jobs) _parseJob(job as Map<String, dynamic>),
    ];
  }

  @override
  Future<void> rerunWorkflowRun(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async {
    await _post('${_repoPath(slug)}/actions/runs/$runId/rerun', token);
  }

  @override
  Future<void> rerunFailedJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async {
    await _post(
      '${_repoPath(slug)}/actions/runs/$runId/rerun-failed-jobs',
      token,
    );
  }

  @override
  Future<void> cancelWorkflowRun(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async {
    await _post('${_repoPath(slug)}/actions/runs/$runId/cancel', token);
  }

  @override
  Future<String> jobLogs(
    RepoSlug slug,
    int jobId, {
    required String token,
    Future<void>? cancelled,
  }) async {
    final uri = Uri.parse(
      '$baseUrl${_repoPath(slug)}/actions/jobs/$jobId/logs',
    );
    final stop = Completer<void>();
    final abort = Future.any([stop.future, ?cancelled]);
    try {
      return await _downloadLog(uri, token, abort).timeout(logTimeout);
    } on http.ClientException catch (e) {
      throw GitHubApiException(GitHubApiErrorKind.network, e.message);
    } on SocketException catch (e) {
      throw GitHubApiException(GitHubApiErrorKind.network, e.message);
    } on TimeoutException {
      throw const GitHubApiException(
        GitHubApiErrorKind.network,
        'GitHub did not respond in time. Try again.',
      );
    } finally {
      stop.complete();
    }
  }

  Future<String> _downloadLog(
    Uri uri,
    String token,
    Future<void> abort,
  ) async {
    // GitHub answers 302 to a signed blob URL that rejects the auth header,
    // so don't auto-follow: read the redirect, then fetch it unauthenticated.
    final request = http.AbortableRequest('GET', uri, abortTrigger: abort)
      ..followRedirects = false
      ..headers.addAll({
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer $token',
        'X-GitHub-Api-Version': '2022-11-28',
      });
    final first = await _client.send(request).timeout(requestTimeout);
    if (first.statusCode == 302 || first.statusCode == 307) {
      final location = first.headers['location'];
      if (location == null || location.isEmpty) {
        throw const GitHubApiException(
          GitHubApiErrorKind.notFound,
          'GitHub did not return a log location.',
        );
      }
      final log = await _client
          .send(
            http.AbortableRequest(
              'GET',
              Uri.parse(location),
              abortTrigger: abort,
            ),
          )
          .timeout(requestTimeout);
      if (log.statusCode >= 200 && log.statusCode < 300) {
        return _readLogEnd(log);
      }
      throw GitHubApiException(
        GitHubApiErrorKind.notFound,
        'Could not download the job log (${log.statusCode}).',
      );
    }
    // Some setups (and the test client) return the log inline with a 200.
    if (first.statusCode >= 200 && first.statusCode < 300) {
      return _readLogEnd(first);
    }
    // Any other status: reuse the shared error mapping (always throws).
    _decodeResponse(await http.Response.fromStream(first));
    throw const GitHubApiException(
      GitHubApiErrorKind.network,
      'Unexpected response fetching the job log.',
    );
  }

  /// Reads the whole log but holds only its last [maxLogBytes], where the
  /// failure usually is.
  Future<String> _readLogEnd(http.StreamedResponse log) async {
    final kept = Queue<List<int>>();
    var held = 0;
    var total = 0;
    await for (final chunk in log.stream.timeout(requestTimeout)) {
      kept.add(chunk);
      held += chunk.length;
      total += chunk.length;
      while (held - kept.first.length >= maxLogBytes) {
        held -= kept.removeFirst().length;
      }
    }
    final buffer = BytesBuilder(copy: false);
    kept.forEach(buffer.add);
    final bytes = buffer.takeBytes();
    if (total <= maxLogBytes) return utf8.decode(bytes, allowMalformed: true);
    final end = utf8.decode(
      bytes.sublist(bytes.length - maxLogBytes),
      allowMalformed: true,
    );
    String size(int length) =>
        '${(length / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '[This log is ${size(total)}: only the last ${size(maxLogBytes)} '
        'are shown. The full log is on GitHub.]\n'
        '${end.substring(end.indexOf('\n') + 1)}';
  }

  @override
  Future<CheckSummary> prChecks(
    RepoSlug slug,
    String headSha, {
    required String token,
  }) async {
    // A run started again is listed beside the one before it.
    final runs = <(Object?, Object?), Map<String, dynamic>>{};
    final contexts = <Map<String, dynamic>>[];
    String? after;
    do {
      final data = await _graphql(
        token,
        query: r'''
query Checks($owner: String!, $repo: String!, $sha: GitObjectID!, $after: String) {
  repository(owner: $owner, name: $repo) {
    object(oid: $sha) {
      ... on Commit {
        statusCheckRollup {
          contexts(first: 100, after: $after) {
            pageInfo { hasNextPage endCursor }
            nodes {
              ... on CheckRun {
                name status conclusion startedAt detailsUrl checkSuite { id }
              }
              ... on StatusContext { context state targetUrl }
            }
          }
        }
      }
    }
  }
}
''',
        variables: {
          'owner': slug.owner,
          'repo': slug.repo,
          'sha': headSha,
          'after': after,
        },
      );
      final commit = _mapOf(_mapOf(data['repository'])['object']);
      final page = _mapOf(_mapOf(commit['statusCheckRollup'])['contexts']);
      for (final context in _nodesOf(page)) {
        if (context['name'] == null) {
          contexts.add(context);
          continue;
        }
        runs.update(
          (_mapOf(context['checkSuite'])['id'], context['name']),
          (other) => _startedAfter(context, other) ? context : other,
          ifAbsent: () => context,
        );
      }
      after = _nextOf(page);
    } while (after != null);
    var succeeded = 0;
    var failed = 0;
    final checks = <CommitCheck>[];
    var unknown = 0;
    var pending = 0;
    for (final context in contexts.followedBy(runs.values)) {
      // A check run that has not ended has no conclusion, and a commit status
      // has only a state.
      final CheckState state;
      switch (context['state'] ??
          (context['status'] == 'COMPLETED' ? context['conclusion'] : null)) {
        case 'SUCCESS' || 'NEUTRAL' || 'SKIPPED':
          succeeded++;
          state = CheckState.success;
        case null when context['status'] == 'COMPLETED':
          unknown++;
          state = CheckState.none;
        case null || 'PENDING' || 'EXPECTED':
          pending++;
          state = CheckState.pending;
        case 'FAILURE' ||
            'ERROR' ||
            'CANCELLED' ||
            'TIMED_OUT' ||
            'ACTION_REQUIRED' ||
            'STALE' ||
            'STARTUP_FAILURE':
          failed++;
          state = CheckState.failure;
        default:
          unknown++;
          state = CheckState.none;
      }
      final name = context['name'] ?? context['context'];
      if (name is! String || name.trim().isEmpty) continue;
      final details = context['detailsUrl'];
      final link = details ?? context['targetUrl'];
      final uri = link is String ? Uri.tryParse(link) : null;
      final web =
          uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty;
      checks.add((
        name: name.trim(),
        state: state,
        url: web ? uri : null,
        job: web && details != null ? _actionsJob(slug, uri) : null,
      ));
    }
    return CheckSummary(
      total: succeeded + failed + pending + unknown,
      checks: checks,
      succeeded: succeeded,
      failed: failed,
      pending: pending,
    );
  }

  static ({int run, int id})? _actionsJob(RepoSlug slug, Uri uri) {
    if (uri.scheme != 'https' || uri.host != 'github.com' || uri.port != 443) {
      return null;
    }
    if (uri.pathSegments
        case [
          final owner,
          final repo,
          'actions',
          'runs',
          final run,
          'job',
          final job,
        ]
        when owner.toLowerCase() == slug.owner.toLowerCase() &&
            repo.toLowerCase() == slug.repo.toLowerCase()) {
      final runId = int.tryParse(run, radix: 10);
      final id = int.tryParse(job, radix: 10);
      if (runId != null &&
          runId > 0 &&
          id != null &&
          id > 0 &&
          '$runId' == run &&
          '$id' == job) {
        return (run: runId, id: id);
      }
    }
    return null;
  }

  @override
  Future<PullRequestDetail> getPullRequest(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final body = await _get(_pullPath(slug, number), token);
    return _parsePullRequestDetail(body as Map<String, dynamic>);
  }

  @override
  Future<MergedPullRequest?> mergedPullRequestOf(
    RepoSlug slug,
    String branch, {
    required String token,
  }) async {
    final body = await _get(
      '/repos/${slug.owner}/${slug.repo}/pulls',
      token,
      query: {
        'state': 'all',
        'head': '${slug.owner}:$branch',
        'sort': 'created',
        'direction': 'desc',
      },
    );
    for (final pr in (body as List<dynamic>).cast<Map<String, dynamic>>()) {
      if (pr['state'] == 'open') return null;
      if (pr['merged_at'] == null) continue;
      return (
        number: pr['number'] as int,
        base: (pr['base'] as Map<String, dynamic>)['ref'] as String,
      );
    }
    return null;
  }

  @override
  Future<List<PullRequestFile>> listPullRequestFiles(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final body = await _getListPages(
      '${_pullPath(slug, number)}/files',
      token,
    );
    return [
      for (final file in body)
        _parsePullRequestFile(file as Map<String, dynamic>),
    ];
  }

  @override
  Future<List<PullRequestReview>> listPullRequestReviews(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final body = await _getListPages(
      '${_pullPath(slug, number)}/reviews',
      token,
    );
    return [
      for (final review in body) _parseReview(review as Map<String, dynamic>),
    ];
  }

  @override
  Future<List<PullRequestComment>> listPullRequestReviewComments(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final body = await _getListPages(
      '${_pullPath(slug, number)}/comments',
      token,
    );
    return [
      for (final comment in body)
        _parseReviewComment(comment as Map<String, dynamic>),
    ];
  }

  @override
  Future<List<IssueCommentInfo>> listPullRequestIssueComments(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final body = await _getListPages(
      '${_repoPath(slug)}/issues/$number/comments',
      token,
    );
    return [
      for (final comment in body)
        _parseIssueComment(comment as Map<String, dynamic>),
    ];
  }

  @override
  Future<PullRequestDetail> createPullRequest(
    RepoSlug slug,
    CreatePullRequestRequest request, {
    required String token,
  }) async {
    final body = await _post(
      '${_repoPath(slug)}/pulls',
      token,
      body: request.toJson(),
    );
    return _parsePullRequestDetail(body as Map<String, dynamic>);
  }

  @override
  Future<PullRequestDetail> updatePullRequest(
    RepoSlug slug,
    int number,
    UpdatePullRequestRequest request, {
    required String token,
  }) async {
    final body = await _patch(
      _pullPath(slug, number),
      token,
      body: request.toJson(),
    );
    return _parsePullRequestDetail(body as Map<String, dynamic>);
  }

  @override
  Future<PullRequestDetail> markPullRequestReadyForReview(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final detail = await getPullRequest(slug, number, token: token);
    await _graphql(
      token,
      query: r'''
mutation MarkReady($id: ID!) {
  markPullRequestReadyForReview(input: {pullRequestId: $id}) {
    pullRequest { id }
  }
}
''',
      variables: {'id': detail.nodeId},
    );
    return getPullRequest(slug, number, token: token);
  }

  @override
  Future<void> mergePullRequest(
    RepoSlug slug,
    int number,
    MergePullRequestRequest request, {
    required String token,
  }) async {
    try {
      await _put(
        '${_pullPath(slug, number)}/merge',
        token,
        body: request.toJson(),
      );
    } on GitHubApiException catch (e) {
      if (e.kind != GitHubApiErrorKind.conflict) rethrow;
      throw const GitHubApiException(
        GitHubApiErrorKind.conflict,
        'The pull request changed after you opened it, so it was not merged. '
        'Review the new commits, then merge again.',
      );
    }
  }

  @override
  Future<IssueCommentInfo> createIssueComment(
    RepoSlug slug,
    int number,
    String body, {
    required String token,
  }) async {
    final response = await _post(
      '${_repoPath(slug)}/issues/$number/comments',
      token,
      body: {'body': body},
    );
    return _parseIssueComment(response as Map<String, dynamic>);
  }

  @override
  Future<PullRequestReview> createReview(
    RepoSlug slug,
    int number,
    SubmitReviewRequest request, {
    required String token,
  }) async {
    final body = await _post(
      '${_pullPath(slug, number)}/reviews',
      token,
      body: request.toJson(),
    );
    return _parseReview(body as Map<String, dynamic>);
  }

  /// Bounds of what one pull request reads: a thousand threads, and five
  /// hundred comments in a thread.
  static const _threadPages = 20;
  static const _commentPages = 5;

  static const _commentFields = '''
pageInfo { hasNextPage endCursor }
nodes {
  id body createdAt url diffHunk state viewerDidAuthor
  author { login }
}''';

  @override
  Future<ReviewThreads> listReviewThreads(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final threads = <ReviewThread>[];
    var isCut = false;
    CommentsClosed? closed;
    String? after;
    try {
      for (var page = 0; page < _threadPages; page++) {
        final data = await _graphql(
          token,
          query:
              '''
query ReviewThreads(\$owner: String!, \$repo: String!, \$number: Int!, \$after: String) {
  repository(owner: \$owner, name: \$repo) {
    isArchived
    viewerPermission
    pullRequest(number: \$number) {
      locked
      reviewThreads(first: 50, after: \$after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id path isResolved isOutdated subjectType
          line diffSide startLine startDiffSide
          originalLine originalStartLine
          resolvedBy { login }
          viewerCanReply viewerCanResolve viewerCanUnresolve
          comments(first: 100) { $_commentFields }
        }
      }
    }
  }
}
''',
          variables: {
            'owner': slug.owner,
            'repo': slug.repo,
            'number': number,
            'after': after,
          },
        );
        final repository = _mapOf(data['repository']);
        final pull = _mapOf(repository['pullRequest']);
        closed = _closedOf(repository, pull);
        final connection = _mapOf(pull['reviewThreads']);
        for (final node in _nodesOf(connection)) {
          final (thread, :isWhole) = await _readThread(node, token);
          if (thread.comments.isNotEmpty) threads.add(thread);
          if (!isWhole) isCut = true;
        }
        after = _nextOf(connection);
        if (after == null) {
          return ReviewThreads(
            threads,
            gap: isCut ? ReviewThreadsGap.tooMany : null,
            closed: closed,
          );
        }
      }
    } on GitHubApiException catch (e) {
      if (e.kind != GitHubApiErrorKind.rateLimit || threads.isEmpty) rethrow;
      return ReviewThreads(
        threads,
        gap: ReviewThreadsGap.limited,
        closed: closed,
      );
    }
    return ReviewThreads(
      threads,
      gap: ReviewThreadsGap.tooMany,
      closed: closed,
    );
  }

  /// A thread with its comments, and whether they are all there.
  Future<(ReviewThread, {bool isWhole})> _readThread(
    Map<String, dynamic> node,
    String token,
  ) async {
    final id = node['id'] as String;
    var connection = _mapOf(node['comments']);
    final comments = [
      for (final comment in _nodesOf(connection)) _parseThreadComment(comment),
    ];
    for (var page = 1; page < _commentPages; page++) {
      final after = _nextOf(connection);
      if (after == null) break;
      final data = await _graphql(
        token,
        query:
            '''
query ThreadComments(\$id: ID!, \$after: String) {
  node(id: \$id) {
    ... on PullRequestReviewThread {
      comments(first: 100, after: \$after) { $_commentFields }
    }
  }
}
''',
        variables: {'id': id, 'after': after},
      );
      connection = _mapOf(_mapOf(data['node'])['comments']);
      comments.addAll(_nodesOf(connection).map(_parseThreadComment));
    }
    final side = node['diffSide'] as String? ?? 'RIGHT';
    final startSide = node['startDiffSide'] as String?;
    DiffAnchor? anchor(String line, String startLine) => switch ((
      node[line],
      node[startLine],
    )) {
      (final int line, final int? start) => DiffAnchor(
        line: line,
        side: side,
        startLine: start == line && (startSide ?? side) == side ? null : start,
        startSide: startSide,
      ),
      _ => null,
    };
    final isResolved = node['isResolved'] as bool? ?? false;
    final thread = ReviewThread(
      id: id,
      path: node['path'] as String? ?? '',
      comments: comments,
      anchor: anchor('line', 'startLine'),
      originalAnchor: anchor('originalLine', 'originalStartLine'),
      isOnFile: node['subjectType'] == 'FILE',
      isResolved: isResolved,
      isOutdated: node['isOutdated'] as bool? ?? false,
      resolvedBy: _loginOf(node['resolvedBy']),
      canReply: node['viewerCanReply'] as bool? ?? false,
      canResolve:
          node[isResolved ? 'viewerCanUnresolve' : 'viewerCanResolve']
              as bool? ??
          false,
    );
    return (thread, isWhole: _nextOf(connection) == null);
  }

  ReviewThreadComment _parseThreadComment(Map<String, dynamic> comment) =>
      ReviewThreadComment(
        id: comment['id'] as String? ?? '',
        // GitHub shows a deleted account under this name.
        author: _loginOf(comment['author']) ?? 'ghost',
        body: comment['body'] as String? ?? '',
        createdAt: _parseDate(comment['createdAt'] as String?),
        htmlUrl: comment['url'] as String? ?? '',
        diffHunk: comment['diffHunk'] as String? ?? '',
        isPending: comment['state'] == 'PENDING',
        isMine: comment['viewerDidAuthor'] as bool? ?? false,
      );

  static CommentsClosed? _closedOf(
    Map<String, dynamic> repository,
    Map<String, dynamic> pull,
  ) {
    if (repository['isArchived'] == true) return CommentsClosed.archived;
    const writers = {'WRITE', 'MAINTAIN', 'ADMIN'};
    return pull['locked'] == true &&
            !writers.contains(repository['viewerPermission'])
        ? CommentsClosed.locked
        : null;
  }

  static String? _loginOf(Object? user) => _mapOf(user)['login'] as String?;

  static Map<String, dynamic> _mapOf(Object? value) =>
      value is Map<String, dynamic> ? value : const {};

  static Iterable<Map<String, dynamic>> _nodesOf(
    Map<String, dynamic> connection,
  ) => (connection['nodes'] as List<dynamic>? ?? const [])
      .whereType<Map<String, dynamic>>();

  /// The cursor of the next page, or null on the last.
  static String? _nextOf(Map<String, dynamic> connection) =>
      switch (_mapOf(connection['pageInfo'])) {
        {'hasNextPage': true, 'endCursor': final String cursor} => cursor,
        _ => null,
      };

  @override
  Future<List<OwnPost>> listOwnPosts(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    final data = await _graphql(
      token,
      query: r'''
query OwnPosts($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $number) {
      reviews(last: 100) { nodes { id body state viewerDidAuthor } }
      comments(last: 100) { nodes { id body viewerDidAuthor } }
    }
  }
}
''',
      variables: {'owner': slug.owner, 'repo': slug.repo, 'number': number},
    );
    final pull = _mapOf(_mapOf(data['repository'])['pullRequest']);
    return [
      for (final kind in ['reviews', 'comments'])
        for (final post in _nodesOf(_mapOf(pull[kind])))
          if (post['viewerDidAuthor'] == true)
            OwnPost(
              id: post['id'] as String,
              body: post['body'] as String? ?? '',
              state: post['state'] as String?,
            ),
    ];
  }

  @override
  Future<void> replyToReviewThread(
    String threadId,
    String body, {
    required String token,
  }) => _graphql(
    token,
    query: r'''
mutation Reply($id: ID!, $body: String!) {
  addPullRequestReviewThreadReply(
    input: {pullRequestReviewThreadId: $id, body: $body}
  ) {
    comment { id }
  }
}
''',
    variables: {'id': threadId, 'body': body},
  );

  @override
  Future<void> setReviewThreadResolved(
    String threadId, {
    required bool resolved,
    required String token,
  }) => _graphql(
    token,
    query: resolved
        ? r'''
mutation Resolve($id: ID!) {
  resolveReviewThread(input: {threadId: $id}) { thread { id } }
}
'''
        : r'''
mutation Reopen($id: ID!) {
  unresolveReviewThread(input: {threadId: $id}) { thread { id } }
}
''',
    variables: {'id': threadId},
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
  }) async {
    await _post(
      '${_pullPath(slug, number)}/comments',
      token,
      body: {
        'body': body,
        'commit_id': commitSha,
        'path': path,
        ...?anchor?.toJson(),
        if (anchor == null) 'subject_type': 'file',
      },
    );
  }

  @override
  Future<int> countOpenPullRequests(
    RepoSlug slug, {
    required String token,
  }) async {
    final data = await _graphql(
      token,
      query: r'''
query OpenPullRequests($owner: String!, $repo: String!) {
  repository(owner: $owner, name: $repo) {
    pullRequests(states: OPEN) { totalCount }
  }
}
''',
      variables: {'owner': slug.owner, 'repo': slug.repo},
    );
    final pulls = _mapOf(_mapOf(data['repository'])['pullRequests']);
    return pulls['totalCount'] as int;
  }

  PullRequestInfo _parsePullRequest(Map<String, dynamic> pr) {
    final head = pr['head'] as Map<String, dynamic>? ?? const {};
    return PullRequestInfo(
      number: pr['number'] as int,
      title: pr['title'] as String? ?? '',
      author: (pr['user'] as Map<String, dynamic>?)?['login'] as String? ?? '',
      isDraft: pr['draft'] as bool? ?? false,
      headRef: head['ref'] as String? ?? '',
      baseRef: (pr['base'] as Map<String, dynamic>?)?['ref'] as String? ?? '',
      headSha: head['sha'] as String? ?? '',
      htmlUrl: pr['html_url'] as String? ?? '',
      updatedAt:
          DateTime.tryParse(pr['updated_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }

  PullRequestDetail _parsePullRequestDetail(Map<String, dynamic> pr) {
    final date = pr['merged_at'];
    final mergedAt = date is String ? DateTime.tryParse(date) : null;
    final mergedBy = _mapOf(pr['merged_by'])['login'];
    final head = pr['head'] as Map<String, dynamic>? ?? const {};
    final base = pr['base'] as Map<String, dynamic>? ?? const {};
    return PullRequestDetail(
      number: pr['number'] as int,
      nodeId: pr['node_id'] as String? ?? '',
      title: pr['title'] as String? ?? '',
      body: pr['body'] as String? ?? '',
      author: (pr['user'] as Map<String, dynamic>?)?['login'] as String? ?? '',
      state: pr['state'] as String? ?? '',
      isMerged: pr['merged'] == true || mergedAt != null,
      mergedAt: mergedAt,
      mergedBy: mergedBy is String ? mergedBy.trim() : null,
      isDraft: pr['draft'] as bool? ?? false,
      mergeable: pr['mergeable'] as bool?,
      mergeStateStatus:
          pr['merge_state_status'] as String? ??
          pr['mergeable_state'] as String? ??
          '',
      baseRef: base['ref'] as String? ?? '',
      headRef: head['ref'] as String? ?? '',
      headSha: head['sha'] as String? ?? '',
      htmlUrl: pr['html_url'] as String? ?? '',
      createdAt: _parseDate(pr['created_at'] as String?),
      updatedAt: _parseDate(pr['updated_at'] as String?),
    );
  }

  PullRequestFile _parsePullRequestFile(Map<String, dynamic> file) {
    return PullRequestFile(
      filename: file['filename'] as String? ?? '',
      status: file['status'] as String? ?? '',
      additions: file['additions'] as int? ?? 0,
      deletions: file['deletions'] as int? ?? 0,
      changes: file['changes'] as int? ?? 0,
      patch: file['patch'] as String? ?? '',
    );
  }

  PullRequestReview _parseReview(Map<String, dynamic> review) {
    return PullRequestReview(
      id: review['id'] as int? ?? 0,
      user:
          (review['user'] as Map<String, dynamic>?)?['login'] as String? ?? '',
      state: review['state'] as String? ?? '',
      body: review['body'] as String? ?? '',
      submittedAt: _parseOptionalDate(review['submitted_at'] as String?),
      htmlUrl: review['html_url'] as String? ?? '',
    );
  }

  PullRequestComment _parseReviewComment(Map<String, dynamic> comment) {
    return PullRequestComment(
      id: comment['id'] as int? ?? 0,
      user:
          (comment['user'] as Map<String, dynamic>?)?['login'] as String? ?? '',
      body: comment['body'] as String? ?? '',
      path: comment['path'] as String? ?? '',
      side: comment['side'] as String? ?? 'RIGHT',
      line: comment['line'] as int?,
      position: comment['position'] as int?,
      inReplyToId: comment['in_reply_to_id'] as int?,
      createdAt: _parseDate(comment['created_at'] as String?),
      updatedAt: _parseDate(comment['updated_at'] as String?),
      htmlUrl: comment['html_url'] as String? ?? '',
    );
  }

  IssueCommentInfo _parseIssueComment(Map<String, dynamic> comment) {
    return IssueCommentInfo(
      id: comment['id'] as int? ?? 0,
      user:
          (comment['user'] as Map<String, dynamic>?)?['login'] as String? ?? '',
      body: comment['body'] as String? ?? '',
      createdAt: _parseDate(comment['created_at'] as String?),
      updatedAt: _parseDate(comment['updated_at'] as String?),
      htmlUrl: comment['html_url'] as String? ?? '',
    );
  }

  WorkflowRunInfo _parseRun(Map<String, dynamic> run) {
    final pulls = run['pull_requests'];
    final started = run['run_started_at'];
    final sha = run['head_sha'];
    final event = run['event'];
    return WorkflowRunInfo(
      id: run['id'] as int,
      name: run['name'] as String? ?? 'workflow',
      headBranch: run['head_branch'] as String? ?? '',
      headSha: sha is String ? sha.trim() : '',
      event: event is String ? event.trim() : '',
      startedAt: started is String ? DateTime.tryParse(started) : null,
      pullRequests: [
        if (pulls is List)
          for (final pr in pulls)
            if (pr case {'number': final int n} when n > 0) n,
      ],
      status: run['status'] as String? ?? 'completed',
      conclusion: run['conclusion'] as String?,
      htmlUrl: run['html_url'] as String? ?? '',
      createdAt:
          DateTime.tryParse(run['created_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      updatedAt:
          DateTime.tryParse(run['updated_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }

  WorkflowJob _parseJob(Map<String, dynamic> job) {
    final steps = job['steps'] as List<dynamic>? ?? const [];
    return WorkflowJob(
      id: job['id'] as int? ?? 0,
      name: job['name'] as String? ?? 'job',
      status: job['status'] as String? ?? 'completed',
      conclusion: job['conclusion'] as String?,
      htmlUrl: job['html_url'] as String? ?? '',
      startedAt: _parseOptionalDate(job['started_at'] as String?),
      completedAt: _parseOptionalDate(job['completed_at'] as String?),
      steps: [
        for (final step in steps) _parseStep(step as Map<String, dynamic>),
      ],
    );
  }

  WorkflowStep _parseStep(Map<String, dynamic> step) {
    return WorkflowStep(
      name: step['name'] as String? ?? '',
      status: step['status'] as String? ?? 'completed',
      conclusion: step['conclusion'] as String?,
      number: step['number'] as int? ?? 0,
      startedAt: _parseOptionalDate(step['started_at'] as String?),
      completedAt: _parseOptionalDate(step['completed_at'] as String?),
    );
  }

  String _repoPath(RepoSlug slug) => '/repos/${slug.owner}/${slug.repo}';

  String _pullPath(RepoSlug slug, int number) =>
      '${_repoPath(slug)}/pulls/$number';

  DateTime _parseDate(String? raw) =>
      DateTime.tryParse(raw ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  DateTime? _parseOptionalDate(String? raw) =>
      raw == null ? null : DateTime.tryParse(raw);

  /// GET [path] with auth headers; decodes JSON and maps every failure shape
  /// to a typed [GitHubApiException].
  Future<dynamic> _get(
    String path,
    String token, {
    Map<String, String> query = const {},
  }) async {
    return _request('GET', path, token, query: query);
  }

  /// Reads every page of a list endpoint. GitHub caps `per_page` at 100; a
  /// short (or empty) page terminates the walk. An exact final page of 100
  /// causes one harmless empty request and avoids coupling this client to Link
  /// header formatting across github.com and GitHub Enterprise.
  Future<List<dynamic>> _getListPages(
    String path,
    String token, {
    Map<String, String> query = const {},
  }) async {
    final all = <dynamic>[];
    for (var page = 1; ; page++) {
      final body = await _get(
        path,
        token,
        query: {...query, 'per_page': '100', 'page': '$page'},
      );
      final items = body as List<dynamic>;
      all.addAll(items);
      if (items.length < 100) return all;
    }
  }

  /// Pagination variant for endpoints whose list is nested in a JSON object
  /// (Actions jobs).
  Future<List<dynamic>> _getMapListPages(
    String path,
    String token, {
    required String key,
    Map<String, String> query = const {},
  }) async {
    final all = <dynamic>[];
    for (var page = 1; ; page++) {
      final body = await _get(
        path,
        token,
        query: {...query, 'per_page': '100', 'page': '$page'},
      );
      final items =
          (body as Map<String, dynamic>)[key] as List<dynamic>? ?? const [];
      all.addAll(items);
      if (items.length < 100) return all;
    }
  }

  Future<dynamic> _post(
    String path,
    String token, {
    Object? body,
    Map<String, String> query = const {},
  }) {
    return _request('POST', path, token, body: body, query: query);
  }

  Future<dynamic> _patch(String path, String token, {Object? body}) {
    return _request('PATCH', path, token, body: body);
  }

  Future<dynamic> _put(String path, String token, {Object? body}) {
    return _request('PUT', path, token, body: body);
  }

  /// The `data` of the answer.
  Future<Map<String, dynamic>> _graphql(
    String token, {
    required String query,
    required Map<String, Object?> variables,
  }) async {
    final body = _mapOf(
      await _post(
        '/graphql',
        token,
        body: {'query': query, 'variables': variables},
      ),
    );
    if (body case {'errors': final List<dynamic> errors}) {
      throw _graphqlError(errors);
    }
    return _mapOf(body['data']);
  }

  /// GraphQL answers 200 also when it refuses, and names the reason.
  static GitHubApiException _graphqlError(List<dynamic> errors) {
    final all = errors.whereType<Map<String, dynamic>>();
    final message = all.map((e) => e['message']).whereType<String>().join(' ');
    return switch (all.firstOrNull?['type']) {
      'RATE_LIMITED' || 'RATE_LIMIT' => _limited,
      'NOT_FOUND' => GitHubApiException(
        GitHubApiErrorKind.notFound,
        message.isEmpty ? 'Not found on GitHub.' : message,
      ),
      'FORBIDDEN' || 'INSUFFICIENT_SCOPES' => GitHubApiException(
        GitHubApiErrorKind.auth,
        'GitHub denied access. $message'.trim(),
      ),
      _ => GitHubApiException(
        GitHubApiErrorKind.validation,
        message.isEmpty ? 'GitHub GraphQL request failed.' : message,
      ),
    };
  }

  static const _limited = GitHubApiException(
    GitHubApiErrorKind.rateLimit,
    'GitHub API rate limit reached. Try again later.',
  );

  Future<dynamic> _request(
    String method,
    String path,
    String token, {
    Object? body,
    Map<String, String> query = const {},
  }) async {
    final uri = Uri.parse('$baseUrl$path').replace(queryParameters: query);
    final http.Response response;
    final headers = {
      'Accept': 'application/vnd.github+json',
      'Authorization': 'Bearer $token',
      'X-GitHub-Api-Version': '2022-11-28',
      if (body != null) 'Content-Type': 'application/json',
    };
    final encodedBody = body == null ? null : jsonEncode(body);
    Future<http.Response> send(Uri uri) => switch (method) {
      'GET' => _client.get(uri, headers: headers),
      'POST' => _client.post(
        uri,
        headers: headers,
        body: encodedBody,
      ),
      'PATCH' => _client.patch(
        uri,
        headers: headers,
        body: encodedBody,
      ),
      'PUT' => _client.put(uri, headers: headers, body: encodedBody),
      _ => throw StateError('Unsupported HTTP method $method'),
    }.timeout(requestTimeout);
    try {
      final first = await send(uri);
      final moved = _movedTo(uri, first);
      response = moved == null ? first : await send(moved);
    } on http.ClientException catch (e) {
      throw GitHubApiException(GitHubApiErrorKind.network, e.message);
    } on SocketException catch (e) {
      throw GitHubApiException(GitHubApiErrorKind.network, e.message);
    } on TimeoutException {
      throw const GitHubApiException(
        GitHubApiErrorKind.network,
        'GitHub did not respond in time. Try again.',
      );
    } on FormatException {
      // Its text has the token in it.
      throw const GitHubApiException(
        GitHubApiErrorKind.auth,
        'The token has a character that cannot be sent. Copy it again.',
      );
    }
    return _decodeResponse(response);
  }

  /// Whether [run] is newer than [other]. One that waits has no start yet.
  static bool _startedAfter(
    Map<String, dynamic> run,
    Map<String, dynamic> other,
  ) => switch ((run['startedAt'], other['startedAt'])) {
    (final String start, final String before) => start.compareTo(before) > 0,
    (final start, _) => start == null,
  };

  /// Where GitHub sends a change of a repository that has another name now:
  /// Dart follows only the reads. Never to another server, which would get the
  /// token.
  static Uri? _movedTo(Uri uri, http.Response response) {
    final location = response.headers['location'];
    if (location == null || !const {307, 308}.contains(response.statusCode)) {
      return null;
    }
    final to = Uri.tryParse(location);
    final target = to == null ? null : uri.resolveUri(to);
    return target?.scheme == uri.scheme && target?.authority == uri.authority
        ? target
        : null;
  }

  dynamic _decodeResponse(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.trim().isEmpty) return null;
      try {
        return jsonDecode(response.body);
      } on FormatException {
        // The sign-in page of a network, or a proxy, answered instead.
        throw const GitHubApiException(
          GitHubApiErrorKind.network,
          'The answer did not come from GitHub. Check the connection.',
        );
      }
    }
    final message = _messageOf(response);
    switch (response.statusCode) {
      case 401:
        throw const GitHubApiException(
          GitHubApiErrorKind.auth,
          'GitHub rejected the credential (401). Sign in again.',
        );
      case 403 || 429:
        // The second limit, on requests close together, leaves the first
        // counter alone and says how long to wait.
        if (response.headers['x-ratelimit-remaining'] == '0' ||
            response.headers.containsKey('retry-after') ||
            response.statusCode == 429) {
          throw _limited;
        }
        throw const GitHubApiException(
          GitHubApiErrorKind.auth,
          'GitHub denied access (403). The token may lack scopes.',
        );
      case 404:
        throw const GitHubApiException(
          GitHubApiErrorKind.notFound,
          'Not found on GitHub (404).',
        );
      case 405:
        throw GitHubApiException(GitHubApiErrorKind.mergeBlocked, message);
      case 409:
        throw GitHubApiException(GitHubApiErrorKind.conflict, message);
      case 422:
        throw GitHubApiException(GitHubApiErrorKind.validation, message);
      default:
        throw GitHubApiException(
          GitHubApiErrorKind.network,
          'GitHub API returned ${response.statusCode}.',
        );
    }
  }

  String _messageOf(http.Response response) {
    try {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final message =
          decoded['message'] as String? ??
          'GitHub API returned ${response.statusCode}.';
      // "Validation Failed" alone does not say what to change.
      final reasons = [
        for (final error in decoded['errors'] as List<dynamic>? ?? const [])
          if (error
              case final String reason || {'message': final String reason})
            reason,
      ];
      return reasons.isEmpty ? message : '$message: ${reasons.join(', ')}';
    } on Object {
      return 'GitHub API returned ${response.statusCode}.';
    }
  }
}
