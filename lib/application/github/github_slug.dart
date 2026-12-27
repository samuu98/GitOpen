import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/github/github_models.dart';

final RegExp _slug = RegExp(r'^/*([\w.-]+)/([\w.-]+?)(?:\.git)?/*$');

/// Extracts the `owner/repo` slug from a github.com remote URL in any form git
/// takes, or null for any other host or shape - non-GitHub origins simply
/// hide the GitHub panel. `ssh.github.com` is GitHub's ssh on port 443, for
/// networks that close port 22.
RepoSlug? githubSlugFromRemoteUrl(String url) {
  final host = remoteHost(url);
  if (host != 'github.com' && host != 'ssh.github.com') return null;
  final m = _slug.firstMatch(remotePath(url));
  if (m == null) return null;
  return (owner: m.group(1)!, repo: m.group(2)!);
}
