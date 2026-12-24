import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The file whose history is open, and the place to go back to.
@immutable
final class FileHistoryRequest {
  const FileHistoryRequest({
    required this.repo,
    required this.path,
    required this.back,
    this.at,
    this.committedPath,
    this.focus,
  });

  final RepoLocation repo;
  final String path;

  /// The commit to begin at, or null for the newest version.
  final CommitSha? at;

  /// The last committed name of a file renamed since.
  final String? committedPath;

  /// The section it was opened from, and what had the focus there.
  final MainView back;
  final FocusNode? focus;
}

final fileHistoryRequestProvider = StateProvider<FileHistoryRequest?>(
  (_) => null,
);

/// The section under way: while the history of a file is open, the one it was
/// opened from.
final mainSectionProvider = Provider<MainView>((ref) {
  final view = ref.watch(mainViewProvider);
  return view == MainView.fileHistory
      ? ref.watch(fileHistoryRequestProvider)?.back ?? MainView.graph
      : view;
});

/// Opens the history of the file at [path] over the current section.
void openFileHistory(
  WidgetRef ref,
  RepoLocation repo,
  String path, {
  CommitSha? at,
  String? committedPath,
}) {
  final open = ref.read(mainViewProvider) == MainView.fileHistory
      ? ref.read(fileHistoryRequestProvider)
      : null;
  ref.read(fileHistoryRequestProvider.notifier).state = FileHistoryRequest(
    repo: repo,
    path: path,
    at: at,
    committedPath: committedPath,
    back: ref.read(mainSectionProvider),
    focus: open == null ? FocusManager.instance.primaryFocus : open.focus,
  );
  showView(ref, MainView.fileHistory);
}

/// Goes back to where the history was opened from.
void closeFileHistory(WidgetRef ref) {
  final request = ref.read(fileHistoryRequestProvider);
  showView(ref, ref.read(mainSectionProvider));
  final focus = request?.focus;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (focus?.context?.mounted ?? false) focus!.requestFocus();
  });
}
