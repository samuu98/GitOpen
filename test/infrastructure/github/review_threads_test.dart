import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/infrastructure/github/github_rest_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _slug = (owner: 'meridian', repo: 'station');

Map<String, dynamic> _comment(
  String id, {
  String? author = 'ada',
  String state = 'SUBMITTED',
}) => {
  'id': id,
  'body': 'Body of $id',
  'createdAt': '2026-06-11T10:00:00Z',
  'url': 'https://github.com/meridian/station/pull/7#discussion_$id',
  'diffHunk': '@@ -1,2 +1,2 @@\n keep\n-old\n+new',
  'state': state,
  'viewerDidAuthor': author == 'ada',
  'author': author == null ? null : {'login': author},
};

Map<String, dynamic> _connection(List<Object?> nodes, [String? next]) => {
  'pageInfo': {'hasNextPage': next != null, 'endCursor': next},
  'nodes': nodes,
};

Map<String, dynamic> _thread(
  String id, {
  Map<String, dynamic> fields = const {},
  Map<String, dynamic>? comments,
}) => {
  'id': id,
  'path': 'lib/tide.dart',
  'isResolved': false,
  'isOutdated': false,
  'subjectType': 'LINE',
  'line': 12,
  'diffSide': 'RIGHT',
  'startLine': null,
  'startDiffSide': null,
  'originalLine': 12,
  'originalStartLine': null,
  'resolvedBy': null,
  'viewerCanReply': true,
  'viewerCanResolve': true,
  'viewerCanUnresolve': false,
  'comments': comments ?? _connection([_comment('${id}c1')]),
  ...fields,
};

Map<String, dynamic> _page(
  List<Object?> threads, {
  String? next,
  bool locked = false,
  bool archived = false,
  String permission = 'READ',
}) => {
  'data': {
    'repository': {
      'isArchived': archived,
      'viewerPermission': permission,
      'pullRequest': {
        'locked': locked,
        'reviewThreads': _connection(threads, next),
      },
    },
  },
};

/// Answers one after the other, keeping what was asked.
(GitHubRestApi, List<http.Request>) _recorded(List<Object> answers) {
  final asked = <http.Request>[];
  final api = GitHubRestApi(
    client: MockClient((request) async {
      asked.add(request);
      final answer = answers[asked.length - 1];
      return answer is http.Response
          ? answer
          : http.Response.bytes(utf8.encode(jsonEncode(answer)), 200);
    }),
  );
  return (api, asked);
}

Map<String, dynamic> _sent(http.Request request) =>
    jsonDecode(request.body) as Map<String, dynamic>;

Matcher _fails(GitHubApiErrorKind kind, [Object message = anything]) => throwsA(
  isA<GitHubApiException>()
      .having((e) => e.kind, 'kind', kind)
      .having((e) => e.message, 'message', message),
);

void main() {
  Future<ReviewThreads> read(GitHubRestApi api) =>
      api.listReviewThreads(_slug, 7, token: 'secret-token');

  test('reads where a thread is, who wrote it and what it allows', () async {
    final (api, asked) = _recorded([
      _page([
        _thread(
          'range',
          fields: {
            'startLine': 9,
            'startDiffSide': 'LEFT',
            'isResolved': true,
            'resolvedBy': {'login': 'grace'},
            'viewerCanUnresolve': true,
            'viewerCanResolve': false,
          },
          comments: _connection([
            _comment('a'),
            _comment('b', author: null, state: 'PENDING'),
          ]),
        ),
        _thread('left', fields: {'diffSide': 'LEFT', 'line': 4}),
      ]),
    ]);

    final [range, left] = (await read(api)).threads;

    expect(
      range.anchor,
      const DiffAnchor(
        line: 12,
        side: 'RIGHT',
        startLine: 9,
        startSide: 'LEFT',
      ),
    );
    expect(range.isResolved, isTrue);
    expect(range.resolvedBy, 'grace');
    expect(range.canResolve, isTrue);
    expect(range.comments.map((c) => c.author), ['ada', 'ghost']);
    expect(range.comments.map((c) => c.isPending), [false, true]);
    expect(range.comments.first.isMine, isTrue);
    expect(range.comments.first.createdAt, DateTime.utc(2026, 6, 11, 10));
    expect(left.anchor, const DiffAnchor(line: 4, side: 'LEFT'));

    final request = asked.single;
    expect(request.method, 'POST');
    expect('${request.url}', 'https://api.github.com/graphql?');
    expect(request.headers['Authorization'], 'Bearer secret-token');
    expect(request.body, isNot(contains('secret-token')));
  });

  test('an outdated thread keeps where it was, a file has no lines', () async {
    final (api, _) = _recorded([
      _page([
        _thread(
          'gone',
          fields: {
            'line': null,
            'isOutdated': true,
            'originalLine': 30,
            'originalStartLine': 28,
          },
        ),
        _thread(
          'file',
          fields: {'subjectType': 'FILE', 'line': null, 'originalLine': null},
        ),
      ]),
    ]);

    final [gone, file] = (await read(api)).threads;

    expect(gone.anchor, isNull);
    expect(gone.isOutdated, isTrue);
    expect(
      gone.originalAnchor,
      const DiffAnchor(line: 30, side: 'RIGHT', startLine: 28),
    );
    expect(file.isOnFile, isTrue);
    expect(file.originalAnchor, isNull);
  });

  test('reads every page of the threads and of their comments', () async {
    final (api, asked) = _recorded([
      _page([
        _thread('t1', comments: _connection([_comment('a')], 'more')),
      ], next: 'second'),
      {
        'data': {
          'node': {
            'comments': _connection([_comment('b')]),
          },
        },
      },
      _page([_thread('t2'), null]),
    ]);

    final result = await read(api);

    expect(result.gap, isNull);
    expect(result.threads.map((t) => t.id), ['t1', 't2']);
    expect(result.threads.first.comments.map((c) => c.id), ['a', 'b']);
    expect(_sent(asked[1])['variables'], {'id': 't1', 'after': 'more'});
    expect(
      (_sent(asked[2])['variables'] as Map<String, dynamic>)['after'],
      'second',
    );
  });

  test('stops at its bound and says so', () async {
    var asked = 0;
    final api = GitHubRestApi(
      client: MockClient((_) async {
        asked++;
        return http.Response(
          jsonEncode(_page([_thread('t$asked')], next: 'c$asked')),
          200,
        );
      }),
    );

    final result = await read(api);

    expect(result.gap, ReviewThreadsGap.tooMany);
    expect(result.threads, hasLength(asked));
    expect(asked, 20);
  });

  test('says so also when one thread holds more than its bound', () async {
    final api = GitHubRestApi(
      client: MockClient((request) async {
        final variables = _sent(request)['variables'] as Map<String, dynamic>;
        final comments = _connection([_comment('c')], 'more');
        return http.Response(
          jsonEncode(
            variables.containsKey('id')
                ? {
                    'data': {
                      'node': {'comments': comments},
                    },
                  }
                : _page([_thread('t1', comments: comments)]),
          ),
          200,
        );
      }),
    );

    final result = await read(api);

    expect(result.gap, ReviewThreadsGap.tooMany);
    expect(result.threads.single.comments.length, greaterThan(1));
  });

  test('a review goes on the commit that was read', () async {
    final (api, asked) = _recorded([
      {'id': 1, 'user': null, 'state': 'COMMENTED', 'body': 'Hm'},
    ]);
    await api.createReview(
      _slug,
      7,
      const SubmitReviewRequest(
        event: 'COMMENT',
        body: 'Hm',
        commitSha: 'head',
        comments: [
          DraftReviewComment(
            path: 'lib/tide.dart',
            body: 'Why?',
            anchor: DiffAnchor(line: 14, side: 'RIGHT', startLine: 13),
          ),
        ],
      ),
      token: 'secret-token',
    );
    expect(_sent(asked.single), {
      'event': 'COMMENT',
      'body': 'Hm',
      'commit_id': 'head',
      'comments': [
        {
          'path': 'lib/tide.dart',
          'body': 'Why?',
          'line': 14,
          'side': 'RIGHT',
          'start_line': 13,
          'start_side': 'RIGHT',
        },
      ],
    });
  });

  test('a limit half way keeps what was read, at the start it fails', () async {
    final limited = {
      'errors': [
        {'type': 'RATE_LIMITED', 'message': 'API rate limit exceeded'},
      ],
    };
    final (half, _) = _recorded([
      _page([_thread('t1')], next: 'second', locked: true),
      limited,
    ]);
    final result = await read(half);
    expect(result.threads.single.id, 't1');
    expect(result.gap, ReviewThreadsGap.limited);
    expect(result.closed, CommentsClosed.locked);

    await expectLater(
      read(_recorded([limited]).$1),
      _fails(GitHubApiErrorKind.rateLimit),
    );
    await expectLater(
      read(
        _recorded([
          http.Response('{}', 403, headers: {'retry-after': '60'}),
        ]).$1,
      ),
      _fails(GitHubApiErrorKind.rateLimit),
    );
  });

  test('says when the account may not comment', () async {
    Future<CommentsClosed?> closed(Map<String, dynamic> page) async =>
        (await read(_recorded([page]).$1)).closed;

    expect(await closed(_page([])), isNull);
    expect(await closed(_page([], locked: true)), CommentsClosed.locked);
    expect(await closed(_page([], locked: true, permission: 'WRITE')), isNull);
    expect(
      await closed(_page([], archived: true, permission: 'ADMIN')),
      CommentsClosed.archived,
    );
  });

  test('errors keep their reason and never the token', () async {
    Map<String, dynamic> error(String type, String message) => {
      'data': null,
      'errors': [
        {'type': type, 'message': message},
      ],
    };
    for (final (answer, kind, message) in [
      (
        error('FORBIDDEN', 'Resource not accessible'),
        GitHubApiErrorKind.auth,
        'GitHub denied access. Resource not accessible',
      ),
      (
        error('NOT_FOUND', 'Could not resolve to a Repository'),
        GitHubApiErrorKind.notFound,
        'Could not resolve to a Repository',
      ),
      (
        error('UNPROCESSABLE', 'Already resolved'),
        GitHubApiErrorKind.validation,
        'Already resolved',
      ),
      (
        http.Response('<html>Sign in to the network</html>', 200),
        GitHubApiErrorKind.network,
        'The answer did not come from GitHub. Check the connection.',
      ),
    ]) {
      await expectLater(read(_recorded([answer]).$1), _fails(kind, message));
    }
  });

  test('replies, resolves and reopens by thread', () async {
    final (api, asked) = _recorded(
      List.filled(3, {'data': <String, Object>{}}),
    );

    await api.replyToReviewThread('T1', 'Però sì', token: 't');
    await api.setReviewThreadResolved('T1', resolved: true, token: 't');
    await api.setReviewThreadResolved('T1', resolved: false, token: 't');

    expect(
      _sent(asked[0])['query'],
      contains('addPullRequestReviewThreadReply'),
    );
    expect(_sent(asked[0])['variables'], {'id': 'T1', 'body': 'Però sì'});
    expect(_sent(asked[1])['query'], contains(' resolveReviewThread('));
    expect(_sent(asked[2])['query'], contains(' unresolveReviewThread('));
  });

  test('comments on a line, on a range and on a file', () async {
    final (api, asked) = _recorded(
      List.filled(3, http.Response('{"id": 1}', 201)),
    );
    Future<void> comment(DiffAnchor? anchor) => api.createReviewComment(
      _slug,
      7,
      'Body',
      commitSha: 'abc',
      path: 'lib/tide.dart',
      anchor: anchor,
      token: 't',
    );

    await comment(const DiffAnchor(line: 3, side: 'LEFT'));
    await comment(
      const DiffAnchor(line: 8, side: 'RIGHT', startLine: 5, startSide: 'LEFT'),
    );
    await comment(null);

    const common = {
      'body': 'Body',
      'commit_id': 'abc',
      'path': 'lib/tide.dart',
    };
    expect(asked[0].url.path, '/repos/meridian/station/pulls/7/comments');
    expect(_sent(asked[0]), {...common, 'line': 3, 'side': 'LEFT'});
    expect(_sent(asked[1]), {
      ...common,
      'line': 8,
      'side': 'RIGHT',
      'start_line': 5,
      'start_side': 'LEFT',
    });
    expect(_sent(asked[2]), {...common, 'subject_type': 'file'});
  });

  test('a refused comment says what GitHub did not like', () async {
    final (api, _) = _recorded([
      http.Response(
        jsonEncode({
          'message': 'Validation Failed',
          'errors': [
            {'message': 'line must be part of the diff'},
            'start_line must precede the end line.',
          ],
        }),
        422,
      ),
    ]);

    await expectLater(
      api.createReviewComment(
        _slug,
        7,
        'Body',
        commitSha: 'abc',
        path: 'a',
        anchor: null,
        token: 't',
      ),
      _fails(
        GitHubApiErrorKind.validation,
        'Validation Failed: line must be part of the diff, '
        'start_line must precede the end line.',
      ),
    );
  });

  test('reads what the account wrote on the pull request itself', () async {
    final (api, asked) = _recorded([
      {
        'data': {
          'repository': {
            'pullRequest': {
              'reviews': {
                'nodes': [
                  {
                    'id': 'r1',
                    'body': 'Good work',
                    'state': 'APPROVED',
                    'viewerDidAuthor': true,
                  },
                  {
                    'id': 'r2',
                    'body': '',
                    'state': 'COMMENTED',
                    'viewerDidAuthor': false,
                  },
                ],
              },
              'comments': {
                'nodes': [
                  {'id': 'c1', 'body': 'Hello', 'viewerDidAuthor': true},
                ],
              },
            },
          },
        },
      },
    ]);

    expect(await api.listOwnPosts(_slug, 7, token: 't'), const [
      OwnPost(id: 'r1', body: 'Good work', state: 'APPROVED'),
      OwnPost(id: 'c1', body: 'Hello'),
    ]);
    expect(asked, hasLength(1));
  });

  test('counts the open pull requests in one request', () async {
    final (api, asked) = _recorded([
      {
        'data': {
          'repository': {
            'pullRequests': {'totalCount': 214},
          },
        },
      },
    ]);

    expect(await api.countOpenPullRequests(_slug, token: 't'), 214);
    expect(asked, hasLength(1));
  });
}
