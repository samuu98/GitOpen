import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/github/github_panel.dart';
import 'package:gitopen/ui/github/pull_request_detail_view.dart';
import 'package:gitopen/ui/github/review_diff.dart';
import 'package:gitopen/ui/github/stacked_pull_requests.dart';
import 'package:gitopen/ui/github/workflow_run_detail_view.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/send_screenshot.dart';

final class _FakeApi implements GitHubApi {
  _FakeApi({
    this.error,
    this.detailDraft = true,
    this.detailMergeStateStatus = 'clean',
    this.runStatus = 'completed',
    this.updateError,
    this.emptyPr = false,
  });
  final GitHubApiException? error;
  final bool detailDraft;
  String detailMergeStateStatus;
  final String runStatus;
  Error? updateError;
  final bool emptyPr;
  CreatePullRequestRequest? createdRequest;
  RepoSlug? createdIn;
  UpdatePullRequestRequest? updatedRequest;
  MergePullRequestRequest? mergedRequest;
  SubmitReviewRequest? submittedReview;
  String? createdIssueComment;
  Exception? commentError;
  bool markedReady = false;
  String headSha = 'a' * 40;
  GitHubApiException? mergeError;
  int filesCalls = 0;
  List<PullRequestFile> files = const [
    PullRequestFile(
      filename: 'lib/widget.dart',
      status: 'modified',
      additions: 2,
      deletions: 1,
      changes: 3,
      patch: '@@ -1 +1,2 @@\n-old\n+new\n+line',
    ),
  ];
  Completer<void>? filesGate;
  bool merged = false;
  Exception? createError;
  Completer<void>? createGate;
  List<WorkflowJob> jobs = const [];
  List<WorkflowRunInfo> extraRuns = const [];
  String jobLog = '';
  int? rerunRunId;
  int? rerunFailedRunId;
  int? cancelRunId;
  int? loggedJobId;
  bool logCancelled = false;
  Completer<void>? detailGate;
  int detailCalls = 0;
  int updateCalls = 0;
  int readyCalls = 0;
  Completer<void>? initialPrGate;
  Completer<void>? runsGate;
  int runsCalls = 0;
  Exception? reviewError;
  Completer<void>? reviewGate;
  int reviewCalls = 0;
  ReviewThreads threads = const ReviewThreads([]);

  @override
  Future<ReviewThreads> listReviewThreads(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => threads;

  @override
  Future<List<OwnPost>> listOwnPosts(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => const [];

  @override
  Future<void> replyToReviewThread(
    String threadId,
    String body, {
    required String token,
  }) async => throw UnimplementedError();

  @override
  Future<void> setReviewThreadResolved(
    String threadId, {
    required bool resolved,
    required String token,
  }) async => throw UnimplementedError();

  @override
  Future<void> createReviewComment(
    RepoSlug slug,
    int number,
    String body, {
    required String commitSha,
    required String path,
    required DiffAnchor? anchor,
    required String token,
  }) async => throw UnimplementedError();

  @override
  Future<int> countOpenPullRequests(
    RepoSlug slug, {
    required String token,
  }) async => throw UnimplementedError();

  @override
  Future<List<PullRequestInfo>> listPullRequests(
    RepoSlug slug, {
    required String token,
  }) async {
    await initialPrGate?.future;
    final err = error;
    if (err != null) throw err;
    if (emptyPr) return [];
    return [
      PullRequestInfo(
        number: 12,
        title: 'Improve the widget',
        author: 'ada',
        isDraft: detailDraft && !markedReady,
        headRef: 'feat/widget',
        baseRef: 'main',
        headSha: 'a' * 40,
        htmlUrl: 'https://github.com/o/r/pull/12',
        updatedAt: DateTime.utc(2026, 6, 11),
      ),
    ];
  }

  @override
  Future<List<WorkflowRunInfo>> listWorkflowRuns(
    RepoSlug slug, {
    required String token,
    String? branch,
  }) async {
    runsCalls++;
    if (runsCalls > 1) await runsGate?.future;
    if (error case final error?) throw error;
    return [
      WorkflowRunInfo(
        id: 9,
        name: 'CI GitOpen',
        headSha: '1234567890abcdef',
        pullRequests: const [37],
        event: 'pull_request',
        headBranch: branch ?? 'main',
        status: runStatus,
        conclusion: runStatus == 'completed' ? 'success' : null,
        htmlUrl: 'https://github.com/o/r/actions/runs/9',
        createdAt: DateTime.utc(2026, 6, 11, 10),
        updatedAt: DateTime.utc(2026, 6, 11, 10, 3, 30),
      ),
      ...extraRuns,
    ];
  }

  @override
  Future<List<WorkflowJob>> listWorkflowJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async => jobs;

  @override
  Future<void> rerunWorkflowRun(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async => rerunRunId = runId;

  @override
  Future<void> rerunFailedJobs(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async => rerunFailedRunId = runId;

  @override
  Future<void> cancelWorkflowRun(
    RepoSlug slug,
    int runId, {
    required String token,
  }) async => cancelRunId = runId;

  @override
  Future<String> jobLogs(
    RepoSlug slug,
    int jobId, {
    required String token,
    Future<void>? cancelled,
  }) async {
    loggedJobId = jobId;
    unawaited(cancelled?.then((_) => logCancelled = true));
    return jobLog;
  }

  CheckSummary checks = const CheckSummary(
    total: 2,
    succeeded: 2,
    failed: 0,
    pending: 0,
  );

  @override
  Future<CheckSummary> prChecks(
    RepoSlug slug,
    String headSha, {
    required String token,
  }) async => checks;

  @override
  Future<PullRequestDetail> getPullRequest(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    detailCalls++;
    if (detailCalls > 1) await detailGate?.future;
    return PullRequestDetail(
      number: number,
      nodeId: 'PR_kwDOExample',
      title: 'Improve the widget',
      body: 'Detailed body',
      author: 'ada',
      state: merged ? 'closed' : updatedRequest?.state ?? 'open',
      isMerged: merged,
      mergedBy: merged ? 'robin' : null,
      mergedAt: merged ? DateTime.utc(2026, 6, 12) : null,
      isDraft: detailDraft && !markedReady,
      mergeable: true,
      mergeStateStatus: detailMergeStateStatus,
      baseRef: 'main',
      headRef: 'feat/widget',
      headSha: headSha,
      htmlUrl: 'https://github.com/o/r/pull/$number',
      createdAt: DateTime.utc(2026, 6, 10),
      updatedAt: DateTime.utc(2026, 6, 11),
    );
  }

  @override
  Future<List<PullRequestFile>> listPullRequestFiles(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    filesCalls++;
    await filesGate?.future;
    return files;
  }

  @override
  Future<List<PullRequestReview>> listPullRequestReviews(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => const [];

  @override
  Future<List<PullRequestComment>> listPullRequestReviewComments(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => const [];

  @override
  Future<List<IssueCommentInfo>> listPullRequestIssueComments(
    RepoSlug slug,
    int number, {
    required String token,
  }) async => const [];

  @override
  Future<MergedPullRequest?> mergedPullRequestOf(
    RepoSlug slug,
    String branch, {
    required String token,
  }) async => null;

  @override
  Future<PullRequestDetail> createPullRequest(
    RepoSlug slug,
    CreatePullRequestRequest request, {
    required String token,
  }) async {
    await createGate?.future;
    if (createError case final error?) throw error;
    createdRequest = request;
    createdIn = slug;
    return getPullRequest(slug, 13, token: token);
  }

  @override
  Future<PullRequestDetail> updatePullRequest(
    RepoSlug slug,
    int number,
    UpdatePullRequestRequest request, {
    required String token,
  }) async {
    final error = updateError;
    if (error != null) throw error;
    updateCalls++;
    updatedRequest = request;
    return getPullRequest(slug, number, token: token);
  }

  @override
  Future<PullRequestDetail> markPullRequestReadyForReview(
    RepoSlug slug,
    int number, {
    required String token,
  }) async {
    readyCalls++;
    markedReady = true;
    return getPullRequest(slug, number, token: token);
  }

  @override
  Future<void> mergePullRequest(
    RepoSlug slug,
    int number,
    MergePullRequestRequest request, {
    required String token,
  }) async {
    mergedRequest = request;
    final error = mergeError;
    if (error != null) throw error;
    merged = true;
  }

  @override
  Future<IssueCommentInfo> createIssueComment(
    RepoSlug slug,
    int number,
    String body, {
    required String token,
  }) async {
    if (commentError case final error?) throw error;
    createdIssueComment = body;
    return IssueCommentInfo(
      id: 1,
      user: 'ada',
      body: body,
      createdAt: DateTime.utc(2026, 6, 11),
      updatedAt: DateTime.utc(2026, 6, 11),
      htmlUrl: 'https://github.com/o/r/pull/$number#issuecomment-1',
    );
  }

  @override
  Future<PullRequestReview> createReview(
    RepoSlug slug,
    int number,
    SubmitReviewRequest request, {
    required String token,
  }) async {
    reviewCalls++;
    submittedReview = request;
    await reviewGate?.future;
    if (reviewError case final error?) throw error;
    return PullRequestReview(
      id: 1,
      user: 'ada',
      state: request.event,
      body: request.body,
      submittedAt: DateTime.utc(2026, 6, 11),
      htmlUrl: 'https://github.com/o/r/pull/$number#pullrequestreview-1',
    );
  }
}

final _mainBranch = pullRequestProposalProvider.overrideWith(
  (_, _) async => (head: null, base: 'main', title: ''),
);

Future<void> _pump(
  WidgetTester tester, {
  required RepoLocation repo,
  required GitHubApi api,
  AuthProfile? profile,
  AppPalette? palette,
  bool settle = true,
  Widget? child,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        _mainBranch,
        gitHubApiProvider.overrideWithValue(api),
        appSettingsProvider.overrideWith(
          (_) => AppSettingsNotifier(FakeSettingsStore()),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        githubSlugProvider.overrideWith(
          (ref, repo) async => (owner: 'o', repo: 'r'),
        ),
        repoActiveProfileProvider.overrideWith((ref, repo) async => profile),
        repoStatusProvider.overrideWith(
          (ref, repo) async => const RepoStatus(
            isDetached: false,
            isBare: false,
            entries: [],
            currentBranch: 'main',
          ),
        ),
      ],
      child: RepaintBoundary(
        key: const Key('shot'),
        child: screenshotApp(
          theme: ThemeData(extensions: [palette ?? AppPalette.dark()]),
          home: Scaffold(
            backgroundColor: (palette ?? AppPalette.dark()).bg1,
            body: ColoredBox(
              color: (palette ?? AppPalette.dark()).bg1,
              child: child ?? GitHubPanel(key: ValueKey(api), repo: repo),
            ),
          ),
        ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);
  final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
  const profile = AuthProfile(
    id: 'p1',
    host: 'github.com',
    username: 'ada',
    spec: AuthGitHubOauth('tok'),
  );

  testWidgets('no usable token shows the sign-in CTA', (tester) async {
    await _pump(tester, repo: repo, api: _FakeApi());
    expect(find.text('Sign in with GitHub'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
  });

  testWidgets('lists open pull requests with their state and checks', (
    tester,
  ) async {
    await _pump(tester, repo: repo, api: _FakeApi(), profile: profile);
    expect(find.text('1 open'), findsOneWidget);
    expect(find.text('#12 ada'), findsOneWidget);
    expect(find.text('Improve the widget'), findsOneWidget);
    expect(find.text('Draft'), findsOneWidget);
    expect(find.text('2/2 passed'), findsOneWidget);
  });

  testWidgets('Actions tab lists runs for the current branch', (tester) async {
    await _pump(tester, repo: repo, api: _FakeApi(), profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    expect(find.text('CI GitOpen'), findsOneWidget);
    expect(find.textContaining('1234567'), findsOneWidget);
    expect(find.textContaining('#37'), findsOneWidget);
    expect(find.text('main'), findsOneWidget);
    expect(find.textContaining('3m 30s'), findsOneWidget);
    expect(find.text('Passed'), findsOneWidget);
  });

  testWidgets('runs stand from the newest and open in that order', (
    tester,
  ) async {
    final api = _FakeApi()
      ..extraRuns = [
        WorkflowRunInfo(
          id: 8,
          name: 'Release',
          headBranch: 'main',
          status: 'completed',
          conclusion: 'failure',
          htmlUrl: '',
          createdAt: DateTime.utc(2026, 6, 10),
          startedAt: DateTime.utc(2026, 6, 12),
          updatedAt: DateTime.utc(2026, 6, 12, 1),
        ),
      ];
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    double top(String title) => tester.getTopLeft(find.text(title)).dy;
    expect(find.text('2 recent runs of main'), findsOneWidget);
    expect(top('Release'), lessThan(top('CI GitOpen')));
    await tester.tap(find.text('Release'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Re-run failed'));
    await tester.pumpAndSettle();
    expect(api.rerunFailedRunId, 8);
    expect(api.rerunRunId, isNull);
  });

  testWidgets('another repository keeps the tab and nothing of the old one', (
    tester,
  ) async {
    final other = RepoLocation(RepoId.newId(), 'other', 'other');
    final otherSlug = Completer<RepoSlug?>();
    final shown = ValueNotifier(repo);
    addTearDown(shown.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitHubApiProvider.overrideWithValue(_FakeApi()),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
          githubSlugProvider.overrideWith(
            (ref, of) =>
                of == repo ? (owner: 'o', repo: 'r') : otherSlug.future,
          ),
          repoActiveProfileProvider.overrideWith((ref, of) async => profile),
          repoStatusProvider.overrideWith(
            (ref, of) async => RepoStatus(
              isDetached: false,
              isBare: false,
              entries: const [],
              currentBranch: of == repo ? 'main' : 'next',
            ),
          ),
        ],
        child: screenshotApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: shown,
              builder: (context, of, _) => GitHubPanel(repo: of),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CI GitOpen'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkflowRunDetailView), findsOneWidget);

    shown.value = other;
    await tester.pump();
    expect(find.text('Not a GitHub repository'), findsNothing);
    otherSlug.complete((owner: 'o', repo: 'other'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkflowRunDetailView), findsNothing);
    expect(find.text('next'), findsOneWidget);

    // Both are known by now: nothing loads in between.
    await tester.tap(find.text('CI GitOpen'));
    await tester.pumpAndSettle();
    shown.value = repo;
    await tester.pumpAndSettle();
    expect(find.byType(WorkflowRunDetailView), findsNothing);
    expect(find.text('main'), findsOneWidget);
  });

  testWidgets('another origin has nothing of the repository before', (
    tester,
  ) async {
    final api = _FakeApi();
    final origin = StateProvider<RepoSlug>((_) => (owner: 'o', repo: 'fork'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          _mainBranch,
          gitHubApiProvider.overrideWithValue(api),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
          githubSlugProvider.overrideWith((ref, _) async => ref.watch(origin)),
          repoActiveProfileProvider.overrideWith((ref, _) async => profile),
          repoStatusProvider.overrideWith(
            (ref, _) async => const RepoStatus(
              isDetached: false,
              isBare: false,
              entries: [],
              currentBranch: 'main',
            ),
          ),
        ],
        child: screenshotApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(body: GitHubPanel(repo: repo)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    expect(find.byType(PullRequestDetailView), findsOneWidget);
    if (find.text('Create PR').evaluate().isEmpty) {
      await tester.tap(find.byTooltip('All pull requests'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Create PR'));
    await tester.pumpAndSettle();

    ProviderScope.containerOf(
      tester.element(find.byType(GitHubPanel)),
    ).read(origin.notifier).state = (
      owner: 'main',
      repo: 'project',
    );
    await tester.pumpAndSettle();
    expect(find.byType(PullRequestDetailView), findsNothing);

    // What was being written goes where it was written for.
    await tester.enterText(
      find.byKey(const Key('create-pr-title')),
      'For the fork',
    );
    await tester.enterText(find.byKey(const Key('create-pr-head')), 'topic');
    await tester.tap(find.text('Create').last);
    await tester.pumpAndSettle();
    expect(api.createdIn, (owner: 'o', repo: 'fork'));
    expect(find.byType(PullRequestDetailView), findsNothing);
  });

  testWidgets('Actions: the list of runs is read again on request', (
    tester,
  ) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    expect(find.text('1 recent run of main'), findsOneWidget);
    final before = api.runsCalls;

    await tester.tap(find.byTooltip('Read the runs again'));
    await tester.pumpAndSettle();

    expect(api.runsCalls, before + 1);
    expect(api.rerunRunId, isNull);
  });

  testWidgets('Actions: re-run all jobs asks first, naming the run', (
    tester,
  ) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Re-run all jobs'));
    await tester.pumpAndSettle();
    expect(find.textContaining('"CI GitOpen" on main'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(api.rerunRunId, isNull);
  });

  testWidgets('Actions: re-run all jobs calls the API', (tester) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Re-run all jobs'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Re-run all jobs'));
    await tester.pumpAndSettle();

    expect(api.rerunRunId, 9);
  });

  testWidgets('Actions: opening a run shows its jobs and steps', (
    tester,
  ) async {
    final api = _FakeApi()
      ..jobs = const [
        WorkflowJob(
          id: 5,
          name: 'build',
          status: 'completed',
          conclusion: 'failure',
          htmlUrl: 'https://github.com/o/r/actions/runs/9/job/5',
          steps: [
            WorkflowStep(
              name: 'checkout',
              status: 'completed',
              conclusion: 'success',
              number: 1,
            ),
            WorkflowStep(
              name: 'unit tests',
              status: 'completed',
              conclusion: 'failure',
              number: 2,
            ),
          ],
        ),
      ];
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('CI GitOpen'));
    await tester.pumpAndSettle();

    expect(find.text('build'), findsOneWidget);
    expect(find.text('3m 30s'), findsOneWidget);
    expect(find.text('checkout'), findsOneWidget);
    expect(find.text('unit tests'), findsOneWidget);
    expect(find.text('Failed'), findsNWidgets(2), reason: 'job and step');
  });

  testWidgets('Re-run all on a run waits for confirmation', (tester) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CI GitOpen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Re-run all'));
    await tester.pumpAndSettle();
    expect(api.rerunRunId, isNull);
    await tester.tap(find.text('Re-run all jobs'));
    await tester.pumpAndSettle();
    expect(api.rerunRunId, 9);
  });

  Future<void> openLog(WidgetTester tester, String log) => _pump(
    tester,
    repo: repo,
    api: _FakeApi()..jobLog = log,
    child: const WorkflowLogDialog(
      slug: (owner: 'o', repo: 'r'),
      token: 'tok',
      jobId: 5,
      jobName: 'Build',
    ),
  );

  testWidgets('long logs open on the first error and move between errors', (
    tester,
  ) async {
    final lines = 'working\n' * 500;
    await openLog(
      tester,
      'start\n$lines'
      '2026-03-01T10:00:00.001Z ##[group]Build\r\n'
      '2026-03-01T10:00:01.001Z ##[error]Missing file\r\n'
      '##[endgroup]\n$lines##[error]Failed tests\n$lines',
    );
    expect(find.text('Missing file').hitTestable(), findsOneWidget);
    expect(find.text('Build'), findsOneWidget);
    expect(find.text('start'), findsNothing);
    await tester.tap(find.byTooltip('Next error'));
    await tester.pumpAndSettle();
    expect(find.text('Failed tests').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Previous error'));
    await tester.pumpAndSettle();
    expect(find.text('Missing file').hitTestable(), findsOneWidget);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.text('Copy all'));
    await tester.pump();
    expect(copied, startsWith('start\n$lines'));
    expect(copied, endsWith('Failed tests\n$lines'));
  });

  testWidgets('a copy of a log has each line on its own, without codes', (
    tester,
  ) async {
    await openLog(
      tester,
      '2026-03-01T10:00:00.000Z ##[command]git fetch\n\n'
      '\x1b[31mthird\x1b[0m\n',
    );
    expect(find.text('git fetch'), findsOneWidget);
    expect(find.text('third'), findsOneWidget);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final drag = await tester.startGesture(
      tester.getTopLeft(find.text('git fetch')) + const Offset(1, 5),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(
      tester.getBottomRight(find.text('third')) - const Offset(-3, 3),
    );
    await tester.pump();
    await drag.up();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied, 'git fetch\n\nthird');
  });

  testWidgets('a log without errors opens at the end and Ctrl+F finds lines', (
    tester,
  ) async {
    await openLog(tester, 'First line\n${'working\n' * 500}Last line\n');
    expect(find.text('Last line').hitTestable(), findsOneWidget);
    expect(find.text('First line'), findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final search = tester.widget<SearchBox>(find.byType(SearchBox));
    expect(search.focusNode.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'first');
    await tester.pumpAndSettle();
    expect(find.text('First line').hitTestable(), findsOneWidget);
  });

  testWidgets('Actions: viewing a job log fetches and shows it', (
    tester,
  ) async {
    final api = _FakeApi()
      ..jobLog = 'compiling sources...\nBUILD DONE'
      ..jobs = const [
        WorkflowJob(
          id: 5,
          name: 'build',
          status: 'completed',
          conclusion: 'success',
          htmlUrl: 'https://github.com/o/r/actions/runs/9/job/5',
          steps: [],
        ),
      ];
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CI GitOpen'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('View job log'));
    await tester.pumpAndSettle();

    expect(api.loggedJobId, 5);
    expect(find.textContaining('compiling sources...'), findsOneWidget);

    expect(api.logCancelled, isFalse);
    Navigator.of(tester.element(find.byType(WorkflowLogDialog))).pop();
    await tester.pumpAndSettle();
    expect(api.logCancelled, isTrue, reason: 'closing stops the download');
  });

  for (final (summary, text) in [
    (
      const CheckSummary(total: 2, succeeded: 2, failed: 0, pending: 0),
      '2/2 passed',
    ),
    (
      const CheckSummary(total: 2, succeeded: 1, failed: 0, pending: 1),
      '1/2 running',
    ),
    (
      const CheckSummary(total: 0, succeeded: 0, failed: 0, pending: 0),
      'No checks',
    ),
    (
      const CheckSummary(total: 1, succeeded: 0, failed: 0, pending: 0),
      'Checks unknown',
    ),
    (
      const CheckSummary(
        total: 2,
        succeeded: 1,
        failed: 1,
        pending: 0,
        checks: [
          (
            name: 'Analyse',
            state: CheckState.success,
            url: null,
            job: (run: 9, id: 41),
          ),
          (
            name: 'Linux build',
            state: CheckState.failure,
            url: null,
            job: (run: 9, id: 42),
          ),
        ],
      ),
      '1/2 failed',
    ),
  ]) {
    testWidgets('PR check details show $text and link to checks', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(800, 500)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _pump(
        tester,
        repo: repo,
        api: _FakeApi()..checks = summary,
        profile: profile,
      );
      if (summary.total == 0) expect(find.text('No checks'), findsOneWidget);
      await tester.tap(find.text('Improve the widget'));
      await tester.pumpAndSettle();
      expect(find.textContaining(text), findsOneWidget);
      expect(find.byTooltip('View checks on GitHub'), findsOneWidget);
      if (summary.succeeded != summary.total || summary.total == 0) {
        expect(find.textContaining('passed'), findsNothing);
      }
      if (summary.failed > 0) {
        await captureWindow('checks');
        expect(find.textContaining('Linux build'), findsOneWidget);
        await tester.tap(find.textContaining(text));
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('Linux build')).dy,
          lessThan(tester.getTopLeft(find.text('Analyse')).dy),
        );
        await tester.tap(find.text('Linux build'));
        await tester.pumpAndSettle();
        final dialog = tester.widget<WorkflowLogDialog>(
          find.byType(WorkflowLogDialog),
        );
        expect(dialog.jobId, 42);
      }
    });
  }

  testWidgets('selecting a PR shows detail and changed files', (tester) async {
    await _pump(tester, repo: repo, api: _FakeApi(), profile: profile);
    expect(find.text('feat/widget into main'), findsOneWidget);

    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();

    expect(find.text('Detailed body'), findsOneWidget);
    expect(find.text('feat/widget into main'), findsOneWidget);
    expect(find.text('lib/widget.dart'), findsOneWidget);
    expect(find.text('new'), findsOneWidget);

    await tester.tap(find.byTooltip('All pull requests'));
    await tester.pumpAndSettle();
    expect(find.text('Detailed body'), findsNothing);
    expect(find.text('1 open'), findsOneWidget);
  });

  testWidgets('a wide window shows the list beside the pull request', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1440, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, repo: repo, api: _FakeApi(), profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();

    expect(find.text('1 open'), findsOneWidget);
    expect(find.text('Detailed body'), findsOneWidget);
    expect(find.byTooltip('All pull requests'), findsNothing);
    expect(
      tester.widget<AppAnimatedRow>(find.byType(AppAnimatedRow).first).selected,
      isTrue,
    );
  });

  // Beside the files, beside them where they then go under their list, and
  // under them.
  for (final width in [1100.0, 800.0, 600.0]) {
    testWidgets('Review leaves the file on screen as it is, at $width', (
      tester,
    ) async {
      tester.view
        ..physicalSize = Size(width, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _FakeApi();
      api.files = [
        ...api.files,
        PullRequestFile(
          filename: 'lib/log.dart',
          status: 'modified',
          additions: 200,
          deletions: 0,
          changes: 200,
          patch: [
            '@@ -1,0 +1,200 @@',
            for (var i = 1; i <= 200; i++) '+entry $i',
          ].join('\n'),
        ),
      ];
      await _pump(
        tester,
        repo: repo,
        api: api,
        profile: profile,
        child: PullRequestDetailView(
          repo: repo,
          slug: const (owner: 'o', repo: 'r'),
          token: 'pat',
          number: 7,
        ),
      );
      await tester.tap(find.text('log.dart'));
      await tester.pumpAndSettle();
      final diff = find.byType(ReviewDiff);
      ScrollPosition position() => tester
          .stateList<ScrollableState>(
            find.descendant(of: diff, matching: find.byType(Scrollable)),
          )
          .firstWhere((s) => s.position.axis == Axis.vertical)
          .position;
      position().jumpTo(1200);
      await tester.pumpAndSettle();
      final view = tester.getRect(diff);
      await tester.tapAt(Offset(view.left + 10, view.center.dy));
      await tester.pumpAndSettle();
      final field = find.descendant(of: diff, matching: find.byType(TextField));
      await tester.enterText(field, 'Half a thought');
      await tester.pumpAndSettle();
      final offset = position().pixels;
      expect(offset, greaterThan(1000));

      final summary = find.byKey(const Key('review-summary-body'));
      for (final isOpen in [true, false]) {
        await tester.tap(find.text('Review').first);
        await tester.pumpAndSettle();
        expect(summary, isOpen ? findsOneWidget : findsNothing);
        expect(tester.widget<ReviewDiff>(diff).path, 'lib/log.dart');
        expect(position().pixels, moreOrLessEquals(offset, epsilon: 60));
        expect(find.text('Half a thought'), findsOneWidget);
        expect(
          tester.widget<TextField>(field).focusNode!.hasFocus,
          isTrue,
          reason: 'open: $isOpen',
        );
      }
    });
  }

  testWidgets('without pull requests one can still be created', (tester) async {
    await _pump(
      tester,
      repo: repo,
      api: _FakeApi(emptyPr: true),
      profile: profile,
    );
    expect(find.text('No open pull requests'), findsOneWidget);
    await tester.tap(find.text('Create PR'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('create-pr-title')), findsOneWidget);
  });

  testWidgets('Review folds the header and borrows unified mode', (
    tester,
  ) async {
    await _pump(tester, repo: repo, api: _FakeApi(), profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SplitDiffToggle));
    await tester.pumpAndSettle();
    bool split() =>
        tester.widget<HunkLines>(find.byType(HunkLines)).rows!.split;
    expect(split(), isTrue);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(split(), isFalse);
    expect(find.text('Detailed body'), findsNothing);
    await tester.tap(find.byType(SplitDiffToggle));
    await tester.pumpAndSettle();
    expect(split(), isTrue);
    await tester.tap(find.byType(SplitDiffToggle));
    await tester.pumpAndSettle();
    expect(split(), isFalse);
    expect(
      ProviderScope.containerOf(tester.element(find.byType(ReviewDiff)))
          .read(diffViewModeProvider),
      DiffViewMode.sideBySide,
    );
    await tester.tap(find.textContaining('Improve the widget'));
    await tester.pumpAndSettle();
    expect(find.text('Detailed body'), findsOneWidget);
    await tester.tap(find.text('Review').first);
    await tester.pumpAndSettle();
    expect(split(), isTrue);
  });

  testWidgets('Create PR dialog calls createPullRequest', (tester) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);

    await tester.tap(find.text('Create PR'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('create-pr-title')), 'New PR');
    await tester.enterText(find.byKey(const Key('create-pr-body')), 'Body');
    await tester.enterText(find.byKey(const Key('create-pr-base')), 'main');
    await tester.enterText(
      find.byKey(const Key('create-pr-head')),
      'feat/widget',
    );
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();

    expect(api.createdRequest?.title, 'New PR');
    expect(api.createdRequest?.base, 'main');
  });

  testWidgets('what a pull request says stays until GitHub takes it', (
    tester,
  ) async {
    final api = _FakeApi()
      ..createGate = Completer<void>()
      ..createError = const GitHubApiException(
        GitHubApiErrorKind.validation,
        'No commits between main and feat/widget.',
      );
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Create PR'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('create-pr-title')), 'New PR');
    await tester.enterText(find.byKey(const Key('create-pr-body')), 'Reasons');
    await tester.enterText(
      find.byKey(const Key('create-pr-head')),
      'feat/widget',
    );
    await tester.tap(find.text('Create'));
    await tester.pump();

    // Not closed on the way either, nor sent twice.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tapAt(const Offset(4, 4));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Reasons'), findsOneWidget);
    expect(find.text('Create'), findsNothing);

    api.createGate!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('No commits between main'), findsOneWidget);
    expect(find.text('New PR'), findsOneWidget);
    expect(find.text('Reasons'), findsOneWidget);

    api.createError = null;
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(api.createdRequest?.body, 'Reasons');
    expect(find.byKey(const Key('create-pr-title')), findsNothing);
    expect(find.text('Detailed body'), findsOneWidget, reason: 'it opens');
  });

  testWidgets('an edit stays until GitHub takes it', (tester) async {
    final api = _FakeApi(updateError: StateError('Could not update'));
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Title'),
      'Widen the widget',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Widen the widget'), findsOneWidget);
    expect(find.textContaining('Could not update'), findsOneWidget);

    api.updateError = null;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(api.updatedRequest?.title, 'Widen the widget');
    expect(find.text('Save'), findsNothing);
    expect(find.textContaining('Could not update'), findsNothing);
  });

  testWidgets('a merged pull request says so, and cannot be reopened', (
    tester,
  ) async {
    final api = _FakeApi(detailDraft: false);
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm merge'));
    await tester.pumpAndSettle();
    expect(find.text('Merged'), findsOneWidget);
    expect(find.textContaining('by robin'), findsOneWidget);
    expect(find.text('Closed'), findsNothing);
    expect(find.text('Reopen'), findsNothing);
    expect(find.text('Close'), findsNothing);
  });

  testWidgets('waits for GitHub to know whether it can be merged', (
    tester,
  ) async {
    final api = _FakeApi(detailDraft: false, detailMergeStateStatus: 'unknown');
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    final checking = find.text(
      'GitHub is still checking if this can be merged',
    );
    expect(checking, findsOneWidget);

    // Each read after a longer pause than the one before.
    final pauses = <int>[];
    var seconds = 0;
    var calls = api.detailCalls;
    for (var i = 0; i < 600; i++) {
      await tester.pump(const Duration(seconds: 1));
      seconds++;
      if (api.detailCalls == calls) continue;
      calls = api.detailCalls;
      pauses.add(seconds);
      seconds = 0;
    }
    expect(pauses.length, inInclusiveRange(3, 8));
    expect(pauses.toSet().toList()..sort(), pauses);
    expect(checking, findsOneWidget);

    // Asked again by hand, it waits again, and says when it is known.
    await tester.tap(find.byTooltip('Read this pull request again'));
    await tester.pumpAndSettle();
    api.detailMergeStateStatus = 'clean';
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(checking, findsNothing);
    calls = api.detailCalls;
    await tester.pump(const Duration(minutes: 5));
    expect(api.detailCalls, calls);
  });

  testWidgets('stops waiting for the merge check once closed', (tester) async {
    final api = _FakeApi(detailDraft: false, detailMergeStateStatus: 'unknown');
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    var calls = api.detailCalls;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(api.detailCalls, greaterThan(calls));
    calls = api.detailCalls;
    await tester.tap(find.byTooltip('All pull requests'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 5));
    expect(api.detailCalls, calls);
  });

  testWidgets('Merge names the target and warns without preventing a merge', (
    tester,
  ) async {
    final api = _FakeApi(detailDraft: false)
      ..checks = const CheckSummary(
        total: 2,
        succeeded: 0,
        failed: 1,
        pending: 1,
      )
      ..threads = const ReviewThreads([
        ReviewThread(id: 'a', path: 'lib/other.dart', comments: []),
        ReviewThread(
          id: 'b',
          path: 'lib/other.dart',
          comments: [],
          isResolved: true,
        ),
      ]);
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    final merge = find.widgetWithText(AppButton, 'Merge');
    expect(tester.widget<AppButton>(merge).kind, AppButtonKind.secondary);
    await tester.tap(merge);
    await tester.pumpAndSettle();
    for (final words in [
      '#12',
      'Improve the widget',
      'feat/widget into main',
      '1 discussion is open',
      '1 check failed',
      '1 check is running',
    ]) {
      expect(
        find.descendant(
          of: find.byType(AppDialog),
          matching: find.textContaining(words),
        ),
        findsOneWidget,
      );
    }
    await tester.tap(find.text('Confirm merge'));
    await tester.pumpAndSettle();
    expect(api.mergedRequest?.sha, api.headSha);
  });

  testWidgets('Merge PR dialog calls mergePullRequest', (tester) async {
    // A draft PR can't be merged (mirrors GitHub) — use a ready one here.
    final api = _FakeApi(detailDraft: false);
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Squash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm merge'));
    await tester.pumpAndSettle();

    expect(api.mergedRequest?.method, PullRequestMergeMethod.squash);
    expect(api.mergedRequest?.toJson()['sha'], 'a' * 40);
  });

  testWidgets('a merge refused because the head moved reloads the PR', (
    tester,
  ) async {
    final api = _FakeApi(detailDraft: false)
      ..mergeError = const GitHubApiException(
        GitHubApiErrorKind.conflict,
        'head moved',
      );
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    expect(api.filesCalls, 1);

    // The author pushes while the merge dialog is open.
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    api.headSha = 'b' * 40;
    await tester.tap(find.text('Confirm merge'));
    await tester.pumpAndSettle();

    expect(api.mergedRequest?.toJson()['sha'], 'a' * 40);
    expect(find.text('head moved'), findsOneWidget);
    expect(api.filesCalls, 2);

    // Merging again is a new decision, on the head now on screen.
    api.mergeError = null;
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm merge'));
    await tester.pumpAndSettle();
    expect(api.mergedRequest?.toJson()['sha'], 'b' * 40);
    expect(find.text('head moved'), findsNothing);
  });

  testWidgets('Merge is disabled while branch protection blocks it', (
    tester,
  ) async {
    final api = _FakeApi(detailDraft: false, detailMergeStateStatus: 'blocked');
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();

    // The disabled Merge button opens no dialog and triggers no API call.
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();

    expect(find.text('Confirm merge'), findsNothing);
    expect(api.mergedRequest, isNull);
  });

  testWidgets('Ready button marks a draft PR ready for review', (tester) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ready'));
    await tester.pumpAndSettle();

    expect(api.markedReady, isTrue);
  });

  testWidgets('Close button updates PR state to closed', (tester) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Close pull request?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.updatedRequest, isNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close').last);
    await tester.pumpAndSettle();

    expect(api.updatedRequest?.state, 'closed');
  });

  testWidgets('PR mutation remains pending until refreshed detail resolves', (
    tester,
  ) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    api.detailGate = Completer<void>();
    final calls = api.detailCalls;
    await tester.tap(find.text('Ready'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Working…'), findsOneWidget);
    await tester.tap(find.text('Working…'));
    expect(api.markedReady, isTrue);
    expect(api.readyCalls, 1);
    expect(api.detailCalls, greaterThan(calls));
    api.detailGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Ready'), findsNothing);
  });

  testWidgets('PR mutation error stays inline without a snackbar', (
    tester,
  ) async {
    final api = _FakeApi(updateError: StateError('Could not update'));
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not update'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('Cancel workflow run confirmation leaves API untouched', (
    tester,
  ) async {
    final api = _FakeApi(runStatus: 'in_progress');
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    for (
      var i = 0;
      i < 10 && find.byTooltip('Cancel run').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byTooltip('Cancel run'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel run'));
    await tester.pump();
    expect(find.text('Cancel workflow run?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(api.cancelRunId, isNull);
  });

  testWidgets('Rerun stays pending through runs reload and ignores repeat', (
    tester,
  ) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    api.runsGate = Completer<void>();
    final before = api.runsCalls;
    await tester.tap(find.byTooltip('Re-run all jobs'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Re-run all jobs'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byTooltip('Re-run all jobs'));
    expect(api.rerunRunId, 9);
    expect(api.runsCalls, before + 1);
    api.runsGate!.complete();
    await tester.pumpAndSettle();
  });

  /// Opens the pull request with a comment on its last line in the review.
  Future<void> openWithQueued(WidgetTester tester, _FakeApi api) async {
    tester.view
      ..physicalSize = const Size(1000, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    final row = tester.getRect(find.text('line'));
    final diff = tester.getRect(find.byType(ReviewDiff));
    await tester.tapAt(Offset(diff.left + 10, row.center.dy));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Comment on line 2'),
      'Please adjust',
    );
    await tester.pump();
    await tester.tap(find.text('Add to review'));
    await tester.pumpAndSettle();
    expect(find.text('In your review, not sent: line 2'), findsOneWidget);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('includes 1 line comment'), findsOneWidget);
  }

  testWidgets('queues a line comment and submits review', (tester) async {
    final api = _FakeApi();
    await openWithQueued(tester, api);
    await tester.enterText(
      find.byKey(const Key('review-summary-body')),
      'Looks close',
    );
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();

    expect(api.submittedReview?.body, 'Looks close');
    expect(api.submittedReview?.commitSha, 'a' * 40);
    expect(
      api.submittedReview?.comments.single,
      const DraftReviewComment(
        path: 'lib/widget.dart',
        body: 'Please adjust',
        anchor: DiffAnchor(line: 2, side: 'RIGHT'),
      ),
    );
    expect(find.text('Please adjust'), findsNothing);
    expect(find.text('Looks close'), findsNothing);
  });

  testWidgets('a review goes on the commit its lines were read for', (
    tester,
  ) async {
    final api = _FakeApi();
    await openWithQueued(tester, api);
    api
      ..headSha = 'b' * 40
      ..filesGate = Completer<void>();
    await tester.tap(find.byTooltip('Read this pull request again'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Comment'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.submittedReview?.commitSha, 'a' * 40);
    api.filesGate!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('a review that went through unanswered is not sent twice', (
    tester,
  ) async {
    final api = _FakeApi()
      ..reviewError = const GitHubApiException(
        GitHubApiErrorKind.network,
        'Timed out.',
      );
    await openWithQueued(tester, api);
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Timed out.'), findsOneWidget);
    expect(find.text('Please adjust'), findsOneWidget, reason: 'kept');

    api
      ..reviewError = null
      ..threads = ReviewThreads([
        ReviewThread(
          id: 't1',
          path: 'lib/widget.dart',
          anchor: const DiffAnchor(line: 2, side: 'RIGHT'),
          comments: [
            ReviewThreadComment(
              id: 'c1',
              author: 'ada',
              body: 'Please adjust',
              createdAt: DateTime.utc(2026, 6, 11),
              htmlUrl: 'https://github.com/o/r/pull/12#discussion_r1',
              isMine: true,
            ),
          ],
        ),
      ]);
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();
    expect(api.reviewCalls, 1);
    expect(find.text('In your review, not sent: line 2'), findsNothing);
    expect(find.text('Please adjust'), findsOneWidget, reason: 'the thread');
  });

  testWidgets('a review under way or refused is still so once its panel is '
      'opened again', (tester) async {
    final api = _FakeApi()
      ..reviewGate = Completer<void>()
      ..reviewError = const GitHubApiException(
        GitHubApiErrorKind.validation,
        'You cannot approve your own pull request.',
      );
    await openWithQueued(tester, api);
    await tester.tap(find.text('Approve'));
    await tester.pump();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Review').first);
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Submitting…'), findsOneWidget);
    await tester.tap(find.text('Approve'));
    await tester.pump();
    expect(api.reviewCalls, 1);

    await tester.tap(find.text('Review').first);
    await tester.pump(const Duration(milliseconds: 300));
    api.reviewGate!.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('cannot approve your own'), findsOneWidget);
    expect(find.text('Please adjust'), findsOneWidget);
  });

  testWidgets('the page says what the person said, until the head moves', (
    tester,
  ) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    expect(find.text('You approved this'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('review-summary-body')),
      'Name it better',
    );
    await tester.tap(find.text('Request changes'));
    await tester.pumpAndSettle();
    expect(find.text('You approved this'), findsNothing);
    expect(find.text('You asked for changes'), findsOneWidget);

    api.headSha = 'b' * 40;
    await tester.tap(find.byTooltip('Read this pull request again'));
    await tester.pumpAndSettle();
    expect(find.text('You asked for changes'), findsNothing);
  });

  testWidgets('what one account said is not shown to another', (tester) async {
    final api = _FakeApi();
    Future<void> openAs(String token) => _pump(
      tester,
      repo: repo,
      api: api,
      profile: profile,
      child: PullRequestDetailView(
        repo: repo,
        slug: (owner: 'o', repo: 'r'),
        token: token,
        number: 7,
      ),
    );
    await openAs('ada');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    expect(find.text('You approved this'), findsOneWidget);

    await openAs('grace');
    expect(find.text('You approved this'), findsNothing);

    await openAs('ada');
    expect(find.text('You approved this'), findsOneWidget);
  });

  testWidgets('a locked conversation takes no review, and says why', (
    tester,
  ) async {
    final api = _FakeApi()
      ..threads = const ReviewThreads([], closed: CommentsClosed.locked);
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('conversation is locked'), findsNWidgets(2));
    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    expect(api.reviewCalls, 0);
  });

  testWidgets('adds a conversation comment', (tester) async {
    final api = _FakeApi();
    await _pump(tester, repo: repo, api: api, profile: profile);
    await tester.tap(find.text('Improve the widget'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('issue-comment-body')),
      'Top level',
    );
    await tester.ensureVisible(find.text('Add comment'));
    await tester.tap(find.text('Add comment'));
    await tester.pumpAndSettle();

    expect(api.createdIssueComment, 'Top level');
  });

  testWidgets('an error stays with its pull request, and is found again', (
    tester,
  ) async {
    final api = _FakeApi(detailDraft: false)
      ..updateError = StateError('No closing today')
      ..commentError = const GitHubApiException(
        GitHubApiErrorKind.validation,
        'Too many words.',
      );
    final shown = ValueNotifier(12);
    addTearDown(shown.dispose);
    await _pump(
      tester,
      repo: repo,
      api: api,
      profile: profile,
      child: ValueListenableBuilder(
        valueListenable: shown,
        builder: (context, number, _) => PullRequestDetailView(
          key: ValueKey(number),
          repo: repo,
          slug: (owner: 'o', repo: 'r'),
          token: 't',
          number: number,
        ),
      ),
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close').last);
    await tester.pumpAndSettle();
    if (find.text('Add comment').evaluate().isEmpty) {
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
    }
    await tester.enterText(
      find.byKey(const Key('issue-comment-body')),
      'Many words',
    );
    await tester.ensureVisible(find.text('Add comment'));
    await tester.tap(find.text('Add comment'));
    // Answered only after another one was opened.
    shown.value = 13;
    await tester.pumpAndSettle();
    if (find.text('Add comment').evaluate().isEmpty) {
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
    }
    final closing = find.textContaining('No closing today');
    final comment = find.textContaining('Too many words');
    expect(closing, findsNothing);
    expect(comment, findsNothing);
    expect(find.text('Many words'), findsNothing);

    shown.value = 12;
    await tester.pumpAndSettle();
    if (find.text('Add comment').evaluate().isEmpty) {
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
    }
    expect(closing, findsOneWidget);
    expect(find.textContaining('Bad state'), findsNothing);
    expect(comment, findsOneWidget);
    expect(find.text('Many words'), findsOneWidget);

    // Gone once GitHub takes it.
    api
      ..updateError = null
      ..commentError = null;
    await tester.ensureVisible(find.text('Add comment'));
    await tester.tap(find.text('Add comment'));
    await tester.pumpAndSettle();
    expect(comment, findsNothing);
    expect(closing, findsOneWidget);
  });

  testWidgets('a token GitHub refuses leads to signing in again', (
    tester,
  ) async {
    await _pump(
      tester,
      repo: repo,
      api: _FakeApi(
        error: const GitHubApiException(
          GitHubApiErrorKind.auth,
          'GitHub rejected the credential (401). Sign in again.',
        ),
      ),
      profile: profile,
    );
    for (final tab in ['Pull requests', 'Actions']) {
      await tester.tap(find.text(tab).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign in again'));
      await tester.pumpAndSettle();
      final dialog = tester.widget<AuthDialog>(find.byType(AuthDialog));
      expect(dialog.host, 'github.com');
      // The same account, not a second one beside it.
      expect(dialog.editing, profile);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a network error renders inline with a Retry button', (
    tester,
  ) async {
    await _pump(
      tester,
      repo: repo,
      api: _FakeApi(
        error: const GitHubApiException(
          GitHubApiErrorKind.network,
          'GitHub API returned 500.',
        ),
      ),
      profile: profile,
    );
    expect(find.text('GitHub does not answer'), findsOneWidget);
    expect(find.textContaining('GitHub API returned 500'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  for (final (name, palette) in [
    ('dark', AppPalette.dark()),
    ('light', AppPalette.light()),
  ]) {
    testWidgets('GitHub visual states $name', (tester) async {
      final previous = goldenFileComparator;
      final shots = PipelineScreenshotComparator('ux-l8-github');
      goldenFileComparator = shots;
      addTearDown(() => goldenFileComparator = previous);

      Future<void> capture(String state) async {
        final file = 'github_${state}_$name.png';
        await expectLater(
          find.byKey(const Key('shot')),
          matchesGoldenFile(file),
        );
        expect(shots.fileFor(file).existsSync(), isTrue);
      }

      final api = _FakeApi();
      await _pump(
        tester,
        repo: repo,
        api: api,
        profile: profile,
        palette: palette,
      );
      await capture('pr_list');
      expect(
        tester
            .widget<AppAnimatedRow>(find.byType(AppAnimatedRow).first)
            .selected,
        isFalse,
      );
      await tester.tap(find.text('Improve the widget'));
      await tester.pumpAndSettle();
      api.detailGate = Completer<void>();
      await tester.tap(find.text('Ready'));
      await pumpUntilPending(tester, find.byType(CircularProgressIndicator));
      await capture('pr_pending');
      api.detailGate!.complete();
      await tester.pumpAndSettle();
      await capture('pr_reloaded');
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await capture('close_confirmation');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      await mouse.moveTo(tester.getCenter(find.text('Actions')));
      await tester.pump(const Duration(milliseconds: 250));
      await capture('tabs_hover');
      await mouse.removePointer();
      for (var i = 0; i < 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (Focus.of(tester.element(find.text('Pull requests'))).hasFocus) {
          break;
        }
      }
      // The tabs are one stop of the Tab key; the arrows go on from there.
      expect(
        Focus.of(tester.element(find.text('Pull requests'))).hasFocus,
        isTrue,
      );
      await tester.pump(const Duration(milliseconds: 250));
      await capture('tabs_focus');
      await tester.tap(find.text('Actions'));
      await tester.pumpAndSettle();
      api.runsGate = Completer<void>();
      await tester.tap(find.byTooltip('Re-run all jobs'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Re-run all jobs'));
      await pumpUntilPending(tester, find.byType(CircularProgressIndicator));
      await capture('actions_pending');
      api.runsGate!.complete();
      await tester.pumpAndSettle();

      final running = _FakeApi(runStatus: 'in_progress');
      await _pump(
        tester,
        repo: repo,
        api: running,
        profile: profile,
        palette: palette,
      );
      await tester.tap(find.text('Actions'));
      for (
        var i = 0;
        i < 10 && find.byTooltip('Cancel run').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byTooltip('Cancel run'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel workflow run?'), findsOneWidget);
      await capture('cancel_confirmation');
      await tester.tap(find.text('Cancel'));

      final loading = _FakeApi()..initialPrGate = Completer<void>();
      await _pump(
        tester,
        repo: repo,
        api: loading,
        profile: profile,
        palette: palette,
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await capture('loading');
      loading.initialPrGate!.complete();

      await _pump(tester, repo: repo, api: _FakeApi(), palette: palette);
      await capture('sign_in');
      await _pump(
        tester,
        repo: repo,
        api: _FakeApi(emptyPr: true),
        profile: profile,
        palette: palette,
      );
      await capture('empty');
      await _pump(
        tester,
        repo: repo,
        api: _FakeApi(
          error: const GitHubApiException(
            GitHubApiErrorKind.network,
            'GitHub API returned 500.',
          ),
        ),
        profile: profile,
        palette: palette,
      );
      await capture('error');
    });
  }
}
