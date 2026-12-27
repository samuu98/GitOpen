import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

/// Parsed commit-graph search terms.
///
/// The raw search text is parsed into independent filters so the graph can
/// pass them to `git log`.  Supported syntax (all optional, space-separated):
///   * `author:<value>`  — filter by author name/email
///   * `touches:<value>`  (alias `content:<value>`) — pickaxe content search
///   * any remaining bare words — matched against the commit message (grep)
///
/// When [isEmpty], the graph behaves exactly as if no search were active.
@immutable
class CommitSearch {
  const CommitSearch({this.grep, this.author, this.touchingContent});

  /// Parses a raw search string into a [CommitSearch].
  ///
  /// Leading/trailing whitespace is ignored.  Field prefixes are
  /// case-insensitive (`Author:foo` == `author:foo`).  Everything not claimed
  /// by a recognised prefix is concatenated back into the message grep so a
  /// plain query like `fix login` searches messages for `fix login`.
  factory CommitSearch.parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return none;

    String? author;
    String? touchingContent;
    final messageWords = <String>[];

    for (final token in trimmed.split(RegExp(r'\s+'))) {
      final colon = token.indexOf(':');
      if (colon > 0) {
        final field = token.substring(0, colon).toLowerCase();
        final value = token.substring(colon + 1);
        if (value.isNotEmpty) {
          switch (field) {
            case 'author':
              author = value;
              continue;
            case 'touches':
            case 'content':
              touchingContent = value;
              continue;
          }
        }
      }
      messageWords.add(token);
    }

    final grep = messageWords.isEmpty ? null : messageWords.join(' ');
    return CommitSearch(
      grep: grep,
      author: author,
      touchingContent: touchingContent,
    );
  }

  /// The "no search" value — every field null.
  static const none = CommitSearch();

  final String? grep;
  final String? author;
  final String? touchingContent;

  /// Unrecognised terms still search messages literally. Explain a likely
  /// filter if that finds nothing, leaving URLs, times and "fix: ..." alone.
  String? get unknownFilter {
    const known = {'author', 'touches', 'content'};
    final words = grep?.split(' ');
    if (words == null) return null;
    for (final word in words) {
      final colon = word.indexOf(':');
      if (colon < 2) continue;
      final name = word.substring(0, colon);
      if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]*$').hasMatch(name)) continue;
      final value = word.substring(colon + 1);
      if (value.startsWith('//') || value.startsWith(':')) continue;
      if (value.isEmpty &&
          (words.length > 1 || known.contains(name.toLowerCase()))) {
        continue;
      }
      return name;
    }
    return null;
  }

  bool get isEmpty => grep == null && author == null && touchingContent == null;

  @override
  bool operator ==(Object other) =>
      other is CommitSearch &&
      other.grep == grep &&
      other.author == author &&
      other.touchingContent == touchingContent;

  @override
  int get hashCode => Object.hash(grep, author, touchingContent);
}

/// The text of the search field, one per repository. It outlives the views, so
/// the field and the graph can never disagree.
final commitSearchTextProvider = StateProvider.family<String, RepoId>(
  (ref, repo) => '',
);

/// The active search terms of a repository: [CommitSearch.none], and the graph
/// as it was before search existed, until the user types something.
final commitSearchProvider = Provider.family<CommitSearch, RepoId>(
  (ref, repo) => CommitSearch.parse(ref.watch(commitSearchTextProvider(repo))),
);
