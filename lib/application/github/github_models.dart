import 'package:equatable/equatable.dart';

/// `owner/repo` pair identifying a GitHub repository.
typedef RepoSlug = ({String owner, String repo});

/// Aggregated state of a commit's check runs.
enum CheckState { none, pending, success, failure }

typedef CommitCheck = ({
  String name,
  CheckState state,
  Uri? url,
  ({int run, int id})? job,
});

/// Counts of a commit's check runs by outcome. [state] folds them into the
/// single chip the PR list shows - any failure wins, then any pending.
final class CheckSummary extends Equatable {
  const CheckSummary({
    required this.total,
    required this.succeeded,
    required this.failed,
    required this.pending,
    this.checks = const [],
  });
  final int total;
  final int succeeded;
  final int failed;
  final int pending;
  final List<CommitCheck> checks;

  Iterable<String> get failedNames => checks
      .where((check) => check.state == CheckState.failure)
      .map((check) => check.name);

  CheckState get state => total == 0
      ? CheckState.none
      : failed > 0
      ? CheckState.failure
      : pending > 0
      ? CheckState.pending
      : succeeded == total
      ? CheckState.success
      : CheckState.none;

  @override
  List<Object?> get props => [total, succeeded, failed, pending, checks];
}

/// An open pull request, as listed by the GitHub REST API.
final class PullRequestInfo extends Equatable {
  const PullRequestInfo({
    required this.number,
    required this.title,
    required this.author,
    required this.isDraft,
    required this.headRef,
    required this.headSha,
    required this.htmlUrl,
    required this.updatedAt,
    this.baseRef = '',
  });
  final int number;
  final String title;
  final String author;
  final bool isDraft;
  final String headRef;
  final String baseRef;

  /// Sha of the PR's head commit - the ref used for PR check summaries.
  final String headSha;
  final String htmlUrl;
  final DateTime updatedAt;

  @override
  List<Object?> get props => [
    number,
    title,
    author,
    isDraft,
    headRef,
    baseRef,
    headSha,
    htmlUrl,
    updatedAt,
  ];
}

/// A GitHub Actions workflow run. [status] is the raw API value
/// (`queued`/`in_progress`/`completed`); [conclusion] is set only when
/// completed (`success`/`failure`/`cancelled`/...).
final class WorkflowRunInfo extends Equatable {
  const WorkflowRunInfo({
    required this.id,
    required this.name,
    required this.headBranch,
    required this.status,
    required this.htmlUrl,
    required this.createdAt,
    required this.updatedAt,
    this.conclusion,
    this.startedAt,
    this.headSha = '',
    this.pullRequests = const [],
    this.event = '',
  });
  final int id;
  final String name;
  final String headBranch;
  final String status;
  final String? conclusion;
  final String htmlUrl;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? startedAt;
  final String headSha;
  final List<int> pullRequests;
  final String event;

  bool get isCompleted => status == 'completed';
  DateTime get start => startedAt ?? createdAt;
  Duration? get duration =>
      isCompleted ? _duration(conclusion, start, updatedAt) : null;

  @override
  List<Object?> get props => [
    id,
    name,
    headBranch,
    status,
    conclusion,
    htmlUrl,
    createdAt,
    updatedAt,
    startedAt,
    headSha,
    pullRequests,
    event,
  ];
}

Duration? _duration(String? conclusion, DateTime? start, DateTime? end) {
  if (conclusion == 'skipped' ||
      conclusion == 'cancelled' ||
      start == null ||
      start.millisecondsSinceEpoch <= 0 ||
      end == null ||
      end.isBefore(start)) {
    return null;
  }
  return end.difference(start);
}

/// One step of a workflow job. [status] is `queued`/`in_progress`/`completed`;
/// [conclusion] is set only when completed.
final class WorkflowStep extends Equatable {
  const WorkflowStep({
    required this.name,
    required this.status,
    required this.number,
    this.conclusion,
    this.startedAt,
    this.completedAt,
  });
  final String name;
  final String status;
  final String? conclusion;
  final int number;
  final DateTime? startedAt;
  final DateTime? completedAt;

  bool get isCompleted => status == 'completed';

  @override
  List<Object?> get props => [
    name,
    status,
    conclusion,
    number,
    startedAt,
    completedAt,
  ];
}

/// One job of a workflow run, with its ordered [steps]. [status]/[conclusion]
/// follow the same vocabulary as [WorkflowRunInfo].
final class WorkflowJob extends Equatable {
  const WorkflowJob({
    required this.id,
    required this.name,
    required this.status,
    required this.htmlUrl,
    required this.steps,
    this.conclusion,
    this.startedAt,
    this.completedAt,
  });
  final int id;
  final String name;
  final String status;
  final String? conclusion;
  final String htmlUrl;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final List<WorkflowStep> steps;

  bool get isCompleted => status == 'completed';

  /// Wall-clock run time, or null while not finished / not yet started.
  Duration? get duration =>
      isCompleted ? _duration(conclusion, startedAt, completedAt) : null;

  @override
  List<Object?> get props => [
    id,
    name,
    status,
    conclusion,
    htmlUrl,
    startedAt,
    completedAt,
    steps,
  ];
}

enum PullRequestMergeMethod { merge, squash, rebase }

/// Why a pull request can't be merged right now, mirroring GitHub's own merge
/// button (which derives from `mergeable_state`, computed server-side from the
/// branch-protection rules). [none] means it is mergeable.
enum MergeBlock { none, notOpen, draft, conflicts, blocked, behind, checking }

/// A pull request that is merged, and the branch it went into.
typedef MergedPullRequest = ({int number, String base});

final class PullRequestDetail extends Equatable {
  const PullRequestDetail({
    required this.number,
    required this.nodeId,
    required this.title,
    required this.body,
    required this.author,
    required this.state,
    required this.isDraft,
    required this.mergeable,
    required this.mergeStateStatus,
    required this.baseRef,
    required this.headRef,
    required this.headSha,
    required this.htmlUrl,
    required this.createdAt,
    required this.updatedAt,
    this.isMerged = false,
    this.mergedBy,
    this.mergedAt,
  });

  final int number;
  final String nodeId;
  final String title;
  final String body;
  final String author;
  final String state;
  final bool isDraft;
  final bool? mergeable;
  final String mergeStateStatus;
  final String baseRef;
  final String headRef;
  final String headSha;
  final String htmlUrl;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// GitHub calls it closed too, and does not reopen it.
  final bool isMerged;
  final String? mergedBy;
  final DateTime? mergedAt;

  bool get isOpen => !isMerged && state == 'open';

  /// Why the merge button should be disabled, mirroring github.com. GitHub
  /// computes `mergeStateStatus` (from `mergeable_state`) on the server using
  /// the repo's branch-protection rules, so gating on it inherently follows
  /// branch protection: while a *required* check runs the state is `blocked`.
  MergeBlock get mergeBlock {
    if (!isOpen) return MergeBlock.notOpen;
    if (isDraft) return MergeBlock.draft;
    switch (mergeStateStatus) {
      // Mergeable per GitHub: clean, or only non-required checks pending/failing
      // (unstable), or repo has pre-receive hooks (has_hooks).
      case 'clean':
      case 'has_hooks':
      case 'unstable':
        return MergeBlock.none;
      case 'dirty':
        return MergeBlock.conflicts;
      case 'blocked':
        return MergeBlock.blocked;
      case 'behind':
        return MergeBlock.behind;
      case 'draft':
        return MergeBlock.draft;
      // '' / 'unknown' → GitHub is still computing mergeability.
      default:
        return MergeBlock.checking;
    }
  }

  /// Whether the merge button should be enabled, mirroring github.com.
  bool get canMerge => mergeBlock == MergeBlock.none;

  @override
  List<Object?> get props => [
    number,
    nodeId,
    title,
    body,
    author,
    state,
    isDraft,
    mergeable,
    mergeStateStatus,
    baseRef,
    headRef,
    headSha,
    htmlUrl,
    createdAt,
    updatedAt,
    isMerged,
    mergedBy,
    mergedAt,
  ];
}

final class PullRequestFile extends Equatable {
  const PullRequestFile({
    required this.filename,
    required this.status,
    required this.additions,
    required this.deletions,
    required this.changes,
    required this.patch,
  });

  final String filename;
  final String status;
  final int additions;
  final int deletions;
  final int changes;
  final String patch;

  @override
  List<Object?> get props => [
    filename,
    status,
    additions,
    deletions,
    changes,
    patch,
  ];
}

final class PullRequestReview extends Equatable {
  const PullRequestReview({
    required this.id,
    required this.user,
    required this.state,
    required this.body,
    required this.submittedAt,
    required this.htmlUrl,
  });

  final int id;
  final String user;
  final String state;
  final String body;
  final DateTime? submittedAt;
  final String htmlUrl;

  @override
  List<Object?> get props => [id, user, state, body, submittedAt, htmlUrl];
}

final class PullRequestComment extends Equatable {
  const PullRequestComment({
    required this.id,
    required this.user,
    required this.body,
    required this.path,
    required this.side,
    required this.line,
    required this.position,
    required this.inReplyToId,
    required this.createdAt,
    required this.updatedAt,
    required this.htmlUrl,
  });

  final int id;
  final String user;
  final String body;
  final String path;
  final String side;
  final int? line;
  final int? position;
  final int? inReplyToId;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String htmlUrl;

  @override
  List<Object?> get props => [
    id,
    user,
    body,
    path,
    side,
    line,
    position,
    inReplyToId,
    createdAt,
    updatedAt,
    htmlUrl,
  ];
}

final class IssueCommentInfo extends Equatable {
  const IssueCommentInfo({
    required this.id,
    required this.user,
    required this.body,
    required this.createdAt,
    required this.updatedAt,
    required this.htmlUrl,
  });

  final int id;
  final String user;
  final String body;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String htmlUrl;

  @override
  List<Object?> get props => [id, user, body, createdAt, updatedAt, htmlUrl];
}

/// What the account said on a pull request itself: a review, with its [state],
/// or a comment in the conversation, without one.
final class OwnPost extends Equatable {
  const OwnPost({required this.id, required this.body, this.state});

  final String id;
  final String body;
  final String? state;

  @override
  List<Object?> get props => [id, body, state];
}

final class CreatePullRequestRequest extends Equatable {
  const CreatePullRequestRequest({
    required this.title,
    required this.body,
    required this.head,
    required this.base,
    required this.draft,
  });

  final String title;
  final String body;
  final String head;
  final String base;
  final bool draft;

  Map<String, Object?> toJson() => {
    'title': title,
    'body': body,
    'head': head,
    'base': base,
    'draft': draft,
  };

  @override
  List<Object?> get props => [title, body, head, base, draft];
}

final class UpdatePullRequestRequest extends Equatable {
  const UpdatePullRequestRequest({
    this.title,
    this.body,
    this.state,
    this.base,
    this.maintainerCanModify,
  });

  final String? title;
  final String? body;
  final String? state;
  final String? base;
  final bool? maintainerCanModify;

  Map<String, Object?> toJson() => {
    if (title != null) 'title': title,
    if (body != null) 'body': body,
    if (state != null) 'state': state,
    if (base != null) 'base': base,
    if (maintainerCanModify != null)
      'maintainer_can_modify': maintainerCanModify,
  };

  @override
  List<Object?> get props => [title, body, state, base, maintainerCanModify];
}

final class DraftReviewComment extends Equatable {
  const DraftReviewComment({
    required this.path,
    required this.body,
    required this.anchor,
  });

  final String path;
  final String body;
  final DiffAnchor anchor;

  Map<String, Object?> toJson() => {
    'path': path,
    'body': body,
    ...anchor.toJson(),
  };

  @override
  List<Object?> get props => [path, body, anchor];
}

final class SubmitReviewRequest extends Equatable {
  const SubmitReviewRequest({
    required this.event,
    required this.body,
    required this.comments,
    required this.commitSha,
  });

  final String event;
  final String body;
  final List<DraftReviewComment> comments;

  /// The head the reviewer was looking at; the lines of [comments] are in it.
  final String commitSha;

  Map<String, Object?> toJson() => {
    'commit_id': commitSha,
    'event': event,
    'body': body,
    if (comments.isNotEmpty) 'comments': [for (final c in comments) c.toJson()],
  };

  @override
  List<Object?> get props => [event, body, comments, commitSha];
}

final class MergePullRequestRequest extends Equatable {
  const MergePullRequestRequest({
    required this.sha,
    required this.method,
    this.commitTitle,
    this.commitMessage,
  });

  /// Head commit the user reviewed; GitHub answers 409 when the head moved.
  final String sha;
  final PullRequestMergeMethod method;
  final String? commitTitle;
  final String? commitMessage;

  Map<String, Object?> toJson() => {
    'sha': sha,
    'merge_method': method.name,
    if (commitTitle != null && commitTitle!.isNotEmpty)
      'commit_title': commitTitle,
    if (commitMessage != null && commitMessage!.isNotEmpty)
      'commit_message': commitMessage,
  };

  @override
  List<Object?> get props => [sha, method, commitTitle, commitMessage];
}

/// The lines of a pull request's diff a comment is about: one, or a range that
/// begins at [startLine]. A side is `LEFT` for a line of the old file, `RIGHT`
/// for one of the new.
final class DiffAnchor extends Equatable {
  const DiffAnchor({
    required this.line,
    required this.side,
    this.startLine,
    String? startSide,
  }) : startSide = startSide ?? side;

  final int line;
  final String side;
  final int? startLine;
  final String startSide;

  Map<String, Object?> toJson() => {
    'line': line,
    'side': side,
    if (startLine != null) ...{
      'start_line': startLine,
      'start_side': startSide,
    },
  };

  @override
  List<Object?> get props => [line, side, startLine, startSide];
}

/// One comment of a [ReviewThread].
final class ReviewThreadComment extends Equatable {
  const ReviewThreadComment({
    required this.id,
    required this.author,
    required this.body,
    required this.createdAt,
    required this.htmlUrl,
    this.diffHunk = '',
    this.isPending = false,
    this.isMine = false,
  });

  final String id;
  final String author;
  final String body;
  final DateTime createdAt;
  final String htmlUrl;

  /// The hunk it was written on, down to its line.
  final String diffHunk;

  /// Part of a review its author has not submitted: nobody else sees it.
  final bool isPending;
  final bool isMine;

  @override
  List<Object?> get props => [
    id,
    author,
    body,
    createdAt,
    htmlUrl,
    diffHunk,
    isPending,
    isMine,
  ];
}

/// A conversation on some lines of a pull request, or on a whole file.
final class ReviewThread extends Equatable {
  const ReviewThread({
    required this.id,
    required this.path,
    required this.comments,
    this.anchor,
    this.originalAnchor,
    this.isOnFile = false,
    this.isResolved = false,
    this.isOutdated = false,
    this.resolvedBy,
    this.canReply = true,
    this.canResolve = true,
  });

  final String id;
  final String path;

  /// In order of time; the first opened the thread.
  final List<ReviewThreadComment> comments;

  /// Where it is in the diff of today. Null when its lines are gone.
  final DiffAnchor? anchor;

  /// Where it was in the diff it was written on.
  final DiffAnchor? originalAnchor;
  final bool isOnFile;
  final bool isResolved;
  final bool isOutdated;
  final String? resolvedBy;

  /// What GitHub lets the account do. [canResolve] also covers reopening.
  final bool canReply;
  final bool canResolve;

  @override
  List<Object?> get props => [
    id,
    path,
    comments,
    anchor,
    originalAnchor,
    isOnFile,
    isResolved,
    isOutdated,
    resolvedBy,
    canReply,
    canResolve,
  ];
}

/// Why some threads are missing from a [ReviewThreads].
enum ReviewThreadsGap {
  /// GitHub refused more requests for now.
  limited,

  /// More than the app reads.
  tooMany,
}

/// Why the account may not comment on a pull request.
enum CommentsClosed { archived, locked }

/// The threads of a pull request.
final class ReviewThreads extends Equatable {
  const ReviewThreads(this.threads, {this.gap, this.closed});

  final List<ReviewThread> threads;
  final ReviewThreadsGap? gap;

  /// Null when the account may comment.
  final CommentsClosed? closed;

  @override
  List<Object?> get props => [threads, gap, closed];
}
