import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/infrastructure/github/github_rest_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const ({String owner, String repo}) _slug = (owner: 'o', repo: 'r');

GitHubRestApi _api(MockClient client) => GitHubRestApi(client: client);

void main() {
  test('listPullRequests parses the fields the panel shows', () async {
    late Uri captured;
    final client = MockClient((request) async {
      captured = request.url;
      expect(request.headers['Authorization'], 'Bearer tok');
      return http.Response(
        jsonEncode([
          {
            'number': 7,
            'title': 'Add thing',
            'draft': true,
            'html_url': 'https://github.com/o/r/pull/7',
            'updated_at': '2026-06-11T10:00:00Z',
            'user': {'login': 'ada'},
            'base': {'ref': 'release'},
            'head': {'ref': 'feat/x', 'sha': 'a' * 40},
          },
        ]),
        200,
      );
    });
    final prs = await _api(client).listPullRequests(_slug, token: 'tok');
    expect(captured.path, '/repos/o/r/pulls');
    expect(captured.queryParameters['state'], 'open');
    expect(prs, hasLength(1));
    final pr = prs.single;
    expect(pr.number, 7);
    expect(pr.title, 'Add thing');
    expect(pr.author, 'ada');
    expect(pr.isDraft, isTrue);
    expect(pr.headRef, 'feat/x');
    expect(pr.baseRef, 'release');
    expect(pr.headSha, 'a' * 40);
    expect(pr.updatedAt.isUtc, isTrue);
  });

  test('listWorkflowRuns parses runs and passes the branch filter', () async {
    late Uri captured;
    final client = MockClient((request) async {
      captured = request.url;
      return http.Response(
        jsonEncode({
          'workflow_runs': [
            {
              'id': 99,
              'name': 'CI',
              'head_branch': 'main',
              'head_sha': '1234567890abcdef',
              'pull_requests': [
                {'number': 37},
                {'number': -1},
                {'number': 'x'},
              ],
              'event': 'pull_request',
              'run_started_at': '2026-06-11T10:01:00Z',
              'status': 'completed',
              'conclusion': 'success',
              'html_url': 'https://github.com/o/r/actions/runs/99',
              'created_at': '2026-06-11T10:00:00Z',
              'updated_at': '2026-06-11T10:03:30Z',
            },
          ],
        }),
        200,
      );
    });
    final runs = await _api(
      client,
    ).listWorkflowRuns(_slug, token: 'tok', branch: 'main');
    expect(captured.path, '/repos/o/r/actions/runs');
    expect(captured.queryParameters['branch'], 'main');
    final run = runs.single;
    expect(run.id, 99);
    expect(run.isCompleted, isTrue);
    expect(run.conclusion, 'success');
    expect(run.duration, const Duration(minutes: 2, seconds: 30));
    expect(run.headSha, '1234567890abcdef');
    expect(run.pullRequests, [37]);
    expect(run.event, 'pull_request');
  });

  for (final conclusion in ['skipped', 'cancelled']) {
    test('$conclusion runs and jobs have no duration', () async {
      final start = DateTime.utc(2026);
      final end = start.add(const Duration(minutes: 5));
      final job = WorkflowJob(
        id: 2,
        name: 'Test',
        status: 'completed',
        htmlUrl: '',
        steps: const [],
        conclusion: conclusion,
        startedAt: start,
        completedAt: end,
      );
      final run = WorkflowRunInfo(
        id: 3,
        name: 'CI',
        headBranch: 'main',
        status: 'completed',
        conclusion: conclusion,
        htmlUrl: '',
        createdAt: start,
        updatedAt: end,
      );
      expect(job.duration, isNull);
      expect(run.duration, isNull);
    });
  }

  group('Actions management', () {
    test('listWorkflowJobs parses jobs and their steps', () async {
      late Uri captured;
      final client = MockClient((request) async {
        captured = request.url;
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'id': 5,
                'name': 'build',
                'status': 'completed',
                'conclusion': 'failure',
                'html_url': 'https://github.com/o/r/actions/runs/9/job/5',
                'started_at': '2026-06-11T10:00:00Z',
                'completed_at': '2026-06-11T10:01:02Z',
                'steps': [
                  {
                    'name': 'checkout',
                    'status': 'completed',
                    'conclusion': 'success',
                    'number': 1,
                  },
                  {
                    'name': 'test',
                    'status': 'completed',
                    'conclusion': 'failure',
                    'number': 2,
                  },
                ],
              },
            ],
          }),
          200,
        );
      });
      final jobs = await _api(client).listWorkflowJobs(_slug, 9, token: 'tok');
      expect(captured.path, '/repos/o/r/actions/runs/9/jobs');
      final job = jobs.single;
      expect(job.id, 5);
      expect(job.name, 'build');
      expect(job.conclusion, 'failure');
      expect(job.duration, const Duration(minutes: 1, seconds: 2));
      expect(job.steps, hasLength(2));
      expect(job.steps[1].name, 'test');
      expect(job.steps[1].conclusion, 'failure');
    });

    test('rerunWorkflowRun POSTs to /rerun', () async {
      late String method;
      late Uri captured;
      final client = MockClient((request) async {
        method = request.method;
        captured = request.url;
        return http.Response('', 201);
      });
      await _api(client).rerunWorkflowRun(_slug, 9, token: 'tok');
      expect(method, 'POST');
      expect(captured.path, '/repos/o/r/actions/runs/9/rerun');
    });

    test('rerunFailedJobs POSTs to /rerun-failed-jobs', () async {
      late Uri captured;
      final client = MockClient((request) async {
        captured = request.url;
        return http.Response('', 201);
      });
      await _api(client).rerunFailedJobs(_slug, 9, token: 'tok');
      expect(captured.path, '/repos/o/r/actions/runs/9/rerun-failed-jobs');
    });

    test('cancelWorkflowRun POSTs to /cancel', () async {
      late Uri captured;
      final client = MockClient((request) async {
        captured = request.url;
        return http.Response('', 202);
      });
      await _api(client).cancelWorkflowRun(_slug, 9, token: 'tok');
      expect(captured.path, '/repos/o/r/actions/runs/9/cancel');
    });

    test(
      'jobLogs follows the redirect and fetches it unauthenticated',
      () async {
        const blob = 'https://pipelines.blob/logs?sig=abc';
        final client = MockClient((request) async {
          if (request.url.path == '/repos/o/r/actions/jobs/5/logs') {
            expect(request.headers['Authorization'], 'Bearer tok');
            return http.Response('', 302, headers: {'location': blob});
          }
          // The signed redirect target must be fetched WITHOUT the auth header.
          expect(request.url.toString(), blob);
          expect(request.headers.containsKey('Authorization'), isFalse);
          return http.Response('line1\nline2\n', 200);
        });
        final log = await _api(client).jobLogs(_slug, 5, token: 'tok');
        expect(log, 'line1\nline2\n');
      },
    );
  });

  group('prChecks', () {
    http.Response answer(Object? rollup) => http.Response(
      jsonEncode({
        'data': {
          'repository': {
            'object': {'statusCheckRollup': rollup},
          },
        },
      }),
      200,
    );
    Map<String, Object?> page(List<Object?> nodes, {String? next}) => {
      'contexts': {
        'pageInfo': {'hasNextPage': next != null, 'endCursor': next},
        'nodes': nodes,
      },
    };
    const passed = {'status': 'COMPLETED', 'conclusion': 'SUCCESS'};

    test('only Actions job links of this repository lead to a log', () async {
      const path = 'https://github.com/o/r/actions/runs/19/job/';
      final client = MockClient((request) async {
        expect(request.body, contains('detailsUrl'));
        expect(request.body, contains('targetUrl'));
        return answer(
          page([
            for (final (name, url) in [
              ('test', '${path}42?pr=3'),
              ('foreign', 'https://github.com/a/b/actions/runs/19/job/42'),
              ('external', 'https://example.org/o/r/actions/runs/19/job/42'),
              ('bad', '${path}0'),
              ('short', path),
            ])
              {
                'name': name,
                'status': 'COMPLETED',
                'conclusion': 'FAILURE',
                'detailsUrl': url,
              },
            {
              'state': 'SUCCESS',
              'context': 'deploy',
              'targetUrl': 'https://ci.test',
            },
          ]),
        );
      });
      final summary = await _api(client).prChecks(_slug, 'a', token: 't');
      final deploy = summary.checks.singleWhere((c) => c.name == 'deploy');
      expect(deploy.url.toString(), 'https://ci.test');
      expect(summary.checks.map((c) => c.job).nonNulls, [(run: 19, id: 42)]);
    });

    test('counts check runs and commit statuses in one request', () async {
      final asked = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        expect(request.url.path, '/graphql');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        asked.add(body['variables'] as Map<String, dynamic>);
        return answer(
          page([
            passed,
            {'status': 'COMPLETED', 'conclusion': 'NEUTRAL'},
            {'status': 'COMPLETED', 'conclusion': 'SKIPPED'},
            {'status': 'COMPLETED', 'conclusion': 'TIMED_OUT'},
            {'status': 'IN_PROGRESS', 'conclusion': null},
            {'state': 'SUCCESS'},
            {'state': 'FAILURE'},
            {'state': 'ERROR'},
            {'state': 'PENDING'},
            {'state': 'EXPECTED'},
          ]),
        );
      });
      expect(
        await _api(client).prChecks(_slug, 'abc1234', token: 't'),
        const CheckSummary(total: 10, succeeded: 4, failed: 3, pending: 3),
      );
      expect(asked, [
        {'owner': 'o', 'repo': 'r', 'sha': 'abc1234', 'after': null},
      ]);
    });

    test('an unknown conclusion is neither a pass nor a failure', () async {
      final client = MockClient(
        (_) async => answer(
          page([
            passed,
            {'status': 'COMPLETED', 'conclusion': 'UNKNOWN'},
          ]),
        ),
      );
      final checks = await _api(client).prChecks(_slug, 'a', token: 't');
      expect(checks.state, CheckState.none);
    });

    test('a failed status is seen next to a passed check run', () async {
      final client = MockClient(
        (_) async => answer(
          page([
            passed,
            {'state': 'FAILURE', 'context': 'deploy'},
          ]),
        ),
      );
      final checks = await _api(client).prChecks(_slug, 'a', token: 't');
      expect(checks.state, CheckState.failure);
      expect(checks.failedNames, ['deploy']);
    });

    test('only the last run of a check run again counts', () async {
      Map<String, Object?> run(String? started, String? conclusion) => {
        'name': 'build',
        'status': conclusion == null ? 'QUEUED' : 'COMPLETED',
        'conclusion': conclusion,
        'startedAt': started,
        'checkSuite': {'id': 'suite'},
      };
      final failed = run('2026-01-01T10:00:00Z', 'FAILURE');
      final again = run('2026-01-01T11:00:00Z', 'SUCCESS');
      final other = {
        ...failed,
        'checkSuite': {'id': 'other'},
      };
      Future<CheckSummary> checks(List<Object?> nodes) => _api(
        MockClient((_) async => answer(page(nodes))),
      ).prChecks(_slug, 'a', token: 't');

      for (final order in [
        [failed, again],
        [again, failed],
      ]) {
        final green = await checks(order);
        expect(green.total, 1);
        expect(green.checks.single.state, CheckState.success);
        expect(green.state, CheckState.success);
      }
      final queued = await checks([run(null, null), failed]);
      expect(queued.total, 1);
      expect(queued.state, CheckState.pending);
      final both = await checks([other, again]);
      expect(
        (both.total, both.succeeded, both.failed, both.pending),
        (2, 1, 1, 0),
      );
      expect(both.failedNames, ['build']);
    });

    test('reads every page', () async {
      final client = MockClient(
        (request) async => request.body.contains('"after":"next"')
            ? answer(
                page([
                  {'state': 'FAILURE'},
                ]),
              )
            : answer(page([passed], next: 'next')),
      );
      expect(
        await _api(client).prChecks(_slug, 'a', token: 't'),
        const CheckSummary(total: 2, succeeded: 1, failed: 1, pending: 0),
      );
    });

    test('a commit with nothing has none', () async {
      final client = MockClient((_) async => answer(null));
      final checks = await _api(client).prChecks(_slug, 'a', token: 't');
      expect(checks.state, CheckState.none);
    });
  });

  test('a token that cannot be sent is refused without being shown', () async {
    final client = MockClient(
      (request) async => throw FormatException(
        'Invalid HTTP header field value: '
        '"${request.headers['Authorization']}"',
      ),
    );
    await expectLater(
      _api(client).listPullRequests(_slug, token: 'secret\u2026'),
      throwsA(
        isA<GitHubApiException>()
            .having((e) => e.kind, 'kind', GitHubApiErrorKind.auth)
            .having((e) => '$e', 'text', isNot(contains('secret'))),
      ),
    );
  });

  group('a repository renamed on GitHub', () {
    /// Answers for the old name with a redirect to [location].
    ({GitHubRestApi api, List<http.Request> requests}) moved(
      String location, {
      int status = 307,
    }) {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return request.url.path.startsWith('/repos/')
            ? http.Response('{}', status, headers: {'location': location})
            : http.Response(
                jsonEncode(
                  request.url.path.endsWith('/reviews')
                      ? {'id': 1, 'state': 'APPROVED'}
                      : _detailJson(),
                ),
                200,
              );
      });
      return (api: _api(client), requests: requests);
    }

    const at = 'https://api.github.com/repositories/42/pulls';
    final calls = <String, (String, Future<Object?> Function(GitHubRestApi))>{
      'create': (
        at,
        (api) => api.createPullRequest(
          _slug,
          const CreatePullRequestRequest(
            title: 'T',
            body: '',
            head: 'h',
            base: 'b',
            draft: false,
          ),
          token: 't',
        ),
      ),
      'edit': (
        '$at/7',
        (api) => api.updatePullRequest(
          _slug,
          7,
          const UpdatePullRequestRequest(title: 'T'),
          token: 't',
        ),
      ),
      'review': (
        '$at/7/reviews',
        (api) => api.createReview(
          _slug,
          7,
          const SubmitReviewRequest(
            event: 'APPROVE',
            body: '',
            comments: [],
            commitSha: 'a',
          ),
          token: 't',
        ),
      ),
      'merge': (
        '$at/7/merge',
        (api) => api
            .mergePullRequest(
              _slug,
              7,
              const MergePullRequestRequest(
                method: PullRequestMergeMethod.merge,
                sha: 'a',
              ),
              token: 't',
            )
            .then((_) => null),
      ),
    };
    for (final MapEntry(key: name, value: (location, call)) in calls.entries) {
      for (final status in [307, 308]) {
        test('$name follows a $status with the same words', () async {
          final (:api, :requests) = moved(location, status: status);
          await call(api);
          final [first, second] = requests;
          expect(second.url, Uri.parse(location));
          expect(second.method, first.method);
          expect(second.body, first.body);
          expect(second.headers['Authorization'], 'Bearer t');
        });
      }
    }

    for (final elsewhere in [
      'https://evil.example/repositories/42/pulls',
      'http://api.github.com/repositories/42/pulls',
      'https://api.github.com:8443/repositories/42/pulls',
      '//evil.example/x',
    ]) {
      test('the token does not go to $elsewhere', () async {
        final (:api, :requests) = moved(elsewhere);
        await expectLater(
          calls['create']!.$2(api),
          throwsA(isA<GitHubApiException>()),
        );
        expect(requests, hasLength(1));
      });
    }

    test('it is followed once', () async {
      final (:api, :requests) = moved('/repos/o/again/pulls');
      await expectLater(
        calls['create']!.$2(api),
        throwsA(isA<GitHubApiException>()),
      );
      expect(requests, hasLength(2));
    });
  });

  group('pull request details and mutations', () {
    test('getPullRequest parses detail fields', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/repos/o/r/pulls/7');
        return http.Response(jsonEncode(_detailJson()), 200);
      });

      final detail = await _api(client).getPullRequest(
        _slug,
        7,
        token: 'tok',
      );

      expect(detail.number, 7);
      expect(detail.nodeId, 'PR_kwDOExample');
      expect(detail.title, 'Add thing');
      expect(detail.body, 'Body text');
      expect(detail.author, 'ada');
      expect(detail.state, 'open');
      expect(detail.isDraft, isTrue);
      expect(detail.mergeable, isTrue);
      expect(detail.mergeStateStatus, 'clean');
      expect(detail.baseRef, 'main');
      expect(detail.headRef, 'feat/x');
      expect(detail.headSha, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
      expect(detail.isMerged, isFalse);
    });

    test('getPullRequest tells a merged one from a closed one', () async {
      final flag = _api(
        MockClient(
          (_) async => http.Response(
            jsonEncode({..._detailJson(), 'state': 'closed', 'merged': true}),
            200,
          ),
        ),
      );
      final merged = await flag.getPullRequest(_slug, 7, token: 't');
      expect(merged.isMerged, isTrue);
      expect(merged.mergedAt, isNull);
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            ..._detailJson(),
            'state': 'closed',
            'merged_at': '2026-06-11T10:00:00Z',
            'merged_by': {'login': 'robin'},
          }),
          200,
        ),
      );
      final detail = await _api(client).getPullRequest(_slug, 7, token: 't');
      expect(detail.isOpen, isFalse);
      expect(detail.isMerged, isTrue);
      expect(detail.mergedBy, 'robin');
      expect(detail.mergedAt, DateTime.utc(2026, 6, 11, 10));
    });

    test('listPullRequestFiles parses file patches', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/repos/o/r/pulls/7/files');
        return http.Response(
          jsonEncode([
            {
              'filename': 'lib/app.dart',
              'status': 'modified',
              'additions': 2,
              'deletions': 1,
              'changes': 3,
              'patch': '@@ -1,2 +1,3 @@\n old\n+new\n same',
            },
          ]),
          200,
        );
      });

      final files = await _api(
        client,
      ).listPullRequestFiles(_slug, 7, token: 't');

      expect(files.single.filename, 'lib/app.dart');
      expect(files.single.patch, contains('+new'));
    });

    test('listPullRequestFiles follows every API page', () async {
      final pages = <String?>[];
      final client = MockClient((request) async {
        pages.add(request.url.queryParameters['page']);
        expect(request.url.queryParameters['per_page'], '100');
        final page = request.url.queryParameters['page'];
        final files = page == '1'
            ? [
                for (var i = 0; i < 100; i++) {'filename': 'lib/file_$i.dart'},
              ]
            : [
                {'filename': 'lib/file_100.dart'},
              ];
        return http.Response(jsonEncode(files), 200);
      });

      final files = await _api(
        client,
      ).listPullRequestFiles(_slug, 7, token: 't');

      expect(files, hasLength(101));
      expect(files.last.filename, 'lib/file_100.dart');
      expect(pages, ['1', '2']);
    });

    group('mergedPullRequestOf', () {
      Future<MergedPullRequest?> ask(List<Map<String, Object?>> pulls) {
        final client = MockClient((request) async {
          expect(request.url.path, '/repos/o/r/pulls');
          expect(request.url.queryParameters, {
            'state': 'all',
            'head': 'o:feat/x',
            'sort': 'created',
            'direction': 'desc',
          });
          return http.Response(jsonEncode(pulls), 200);
        });
        return _api(client).mergedPullRequestOf(_slug, 'feat/x', token: 't');
      }

      Map<String, Object?> pull(int number, String state, String? mergedAt) => {
        'number': number,
        'state': state,
        'merged_at': mergedAt,
        'base': {'ref': 'main'},
      };

      test('skips one that was closed without a merge', () async {
        final merged = await ask([
          pull(9, 'closed', null),
          pull(8, 'closed', '2026-06-11T09:00:00Z'),
        ]);
        expect(merged, (number: 8, base: 'main'));
      });

      test('is null when the branch has a newer one open', () async {
        final merged = await ask([
          pull(9, 'open', null),
          pull(8, 'closed', '2026-06-11T09:00:00Z'),
        ]);
        expect(merged, isNull);
      });
    });

    test('createPullRequest posts the expected body', () async {
      late Map<String, dynamic> body;
      final client = MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/repos/o/r/pulls');
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_detailJson(number: 8)), 201);
      });

      final created = await _api(client).createPullRequest(
        _slug,
        const CreatePullRequestRequest(
          title: 'New PR',
          body: 'Ready',
          head: 'feat/x',
          base: 'main',
          draft: true,
        ),
        token: 'tok',
      );

      expect(body, {
        'title': 'New PR',
        'body': 'Ready',
        'head': 'feat/x',
        'base': 'main',
        'draft': true,
      });
      expect(created.number, 8);
    });

    test('mergePullRequest maps blocked merge responses', () async {
      final client = MockClient((request) async {
        expect(request.method, 'PUT');
        expect(request.url.path, '/repos/o/r/pulls/7/merge');
        return http.Response(
          jsonEncode({'message': 'Pull Request is not mergeable'}),
          405,
        );
      });

      await expectLater(
        _api(client).mergePullRequest(
          _slug,
          7,
          const MergePullRequestRequest(
            sha: 'abc',
            method: PullRequestMergeMethod.squash,
          ),
          token: 'tok',
        ),
        throwsA(
          isA<GitHubApiException>().having(
            (e) => e.kind,
            'kind',
            GitHubApiErrorKind.mergeBlocked,
          ),
        ),
      );
    });

    test('mergePullRequest sends the sha and explains a moved head', () async {
      final client = MockClient((request) async {
        expect(jsonDecode(request.body), {
          'sha': 'abc',
          'merge_method': 'squash',
        });
        return http.Response(
          jsonEncode({'message': 'Head branch was modified.'}),
          409,
        );
      });

      await expectLater(
        _api(client).mergePullRequest(
          _slug,
          7,
          const MergePullRequestRequest(
            sha: 'abc',
            method: PullRequestMergeMethod.squash,
          ),
          token: 'tok',
        ),
        throwsA(
          isA<GitHubApiException>()
              .having((e) => e.kind, 'kind', GitHubApiErrorKind.conflict)
              .having((e) => e.message, 'message', contains('not merged')),
        ),
      );
    });
  });

  test('maps HTTP failures to typed kinds', () async {
    Future<void> expectKind(
      http.Response response,
      GitHubApiErrorKind kind,
    ) async {
      final client = MockClient((_) async => response);
      await expectLater(
        _api(client).listPullRequests(_slug, token: 't'),
        throwsA(
          isA<GitHubApiException>().having((e) => e.kind, 'kind', kind),
        ),
      );
    }

    await expectKind(http.Response('{}', 401), GitHubApiErrorKind.auth);
    await expectKind(
      http.Response('{}', 403, headers: {'x-ratelimit-remaining': '0'}),
      GitHubApiErrorKind.rateLimit,
    );
    await expectKind(http.Response('{}', 403), GitHubApiErrorKind.auth);
    await expectKind(http.Response('{}', 404), GitHubApiErrorKind.notFound);
    await expectKind(http.Response('boom', 500), GitHubApiErrorKind.network);
  });

  test('maps transport exceptions to network', () async {
    final client = MockClient((_) async {
      throw http.ClientException('connection reset');
    });
    await expectLater(
      _api(client).listPullRequests(_slug, token: 't'),
      throwsA(
        isA<GitHubApiException>().having(
          (e) => e.kind,
          'kind',
          GitHubApiErrorKind.network,
        ),
      ),
    );
  });

  test('maps request timeouts to a retryable network failure', () async {
    final client = MockClient((_) => Completer<http.Response>().future);
    final api = GitHubRestApi(
      client: client,
      requestTimeout: const Duration(milliseconds: 1),
    );

    await expectLater(
      api.listPullRequests(_slug, token: 't'),
      throwsA(
        isA<GitHubApiException>()
            .having((e) => e.kind, 'kind', GitHubApiErrorKind.network)
            .having((e) => e.message, 'message', contains('in time')),
      ),
    );
  });
}

Map<String, dynamic> _detailJson({int number = 7}) => {
  'node_id': 'PR_kwDOExample',
  'number': number,
  'title': 'Add thing',
  'body': 'Body text',
  'state': 'open',
  'draft': true,
  'mergeable': true,
  'mergeable_state': 'clean',
  'html_url': 'https://github.com/o/r/pull/$number',
  'created_at': '2026-06-11T09:00:00Z',
  'updated_at': '2026-06-11T10:00:00Z',
  'user': {'login': 'ada'},
  'base': {'ref': 'main'},
  'head': {'ref': 'feat/x', 'sha': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'},
};
