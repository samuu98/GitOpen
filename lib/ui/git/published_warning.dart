import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final publishedOnProvider = FutureProvider.autoDispose
    .family<String?, (RepoLocation, CommitSha)>((ref, key) {
      final (repo, sha) = key;
      ref.watch(remoteBranchesProvider(repo).future).ignore();
      return ref.watch(gitReadOperationsProvider).publishedOn(repo, sha);
    }, retry: (_, _) => null);

class PublishedWarning extends StatelessWidget {
  const PublishedWarning(this.publication, {this.inset = 18, super.key});
  final AsyncValue<String?> publication;

  /// To the text of the field it stands under.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final remote = publication.value;
    final words = switch (publication) {
      _ when publication.hasError => 'Could not check the server branches.',
      _ when remote != null =>
        'This commit is on $remote. Replacing it there may need a force push.',
      _ => null,
    };
    if (words == null) return const SizedBox.shrink();
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: inset, vertical: 4),
        child: Tooltip(
          message: words,
          child: Text(
            words,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.of(context).body.copyWith(
              color: AppPalette.of(context).accentWarn,
            ),
          ),
        ),
      ),
    );
  }
}
