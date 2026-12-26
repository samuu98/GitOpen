import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/github/github_models.dart';

final RegExp _slug = RegExp(r'^/*([\w.-]+)/([\w.-]+?)(?:\.git)?/*$');

/// Extracts the `owner/repo` slug from a github.com remote URL in any form git
/// takes, or null for any other host or shape - non-GitHub origins simply
/// hide the GitHub panel.
RepoSlug? githubSlugFromRemoteUrl(String url) {
  if (remoteHost(url) != 'github.com') return null;
  final m = _slug.firstMatch(remotePath(url));
  if (m == null) return null;
  return (owner: m.group(1)!, repo: m.group(2)!);
}
