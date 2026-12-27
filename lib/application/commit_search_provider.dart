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
///   * `after:<date>` includes that local day, `before:<date>` excludes it
///   * any remaining bare words — matched against the commit message (grep)
///
/// When [isEmpty], the graph behaves exactly as if no search were active.
@immutable
class CommitSearch {
  const CommitSearch({
    this.grep,
    this.author,
    this.touchingContent,
    this.after,
    this.before,
    this.invalidDate,
  });

  /// Parses a raw search string into a [CommitSearch].
  ///
  /// Leading/trailing whitespace is ignored.  Field prefixes are
  /// case-insensitive (`Author:foo` == `author:foo`).  Everything not claimed
  /// by a recognised prefix is concatenated back into the message grep so a
  /// plain query like `fix login` searches messages for `fix login`.
  factory CommitSearch.parse(String raw, {DateTime? now}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return none;

    String? author;
    String? touchingContent;
    DateTime? after;
    DateTime? before;
    final today = now?.toLocal() ?? DateTime.now();
    final messageWords = <String>[];

    for (final token in trimmed.split(RegExp(r'\s+'))) {
      final colon = token.indexOf(':');
      if (colon > 0) {
        final field = token.substring(0, colon).toLowerCase();
        final value = token.substring(colon + 1);
        if (field == 'after' || field == 'before') {
          final day = _day(value.toLowerCase(), today);
          if (day == null || day.year < 1) {
            return CommitSearch(invalidDate: field);
          }
          if (field == 'after') {
            after = day;
          } else {
            before = day;
          }
          continue;
        }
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
      after: after,
      before: before,
    );
  }

  static DateTime? _day(String value, DateTime today) {
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      final [year, month, day] = value.split('-').map(int.parse).toList();
      final date = DateTime(year, month, day);
      if (date.year != year || date.month != month || date.day != day) {
        return null;
      }
      return date;
    }
    final DateTime(:year, :month, :day) = today;
    if (value == 'today') return DateTime(year, month, day);
    if (value == 'yesterday') return DateTime(year, month, day - 1);
    final match = RegExp(r'^(\d+)([dwm])$').firstMatch(value);
    if (match == null) return null;
    final n = int.tryParse(match[1]!);
    if (n == null || n > 366 * year) return null;
    final unit = match[2];
    if (unit == 'm') {
      final last = DateTime(year, month - n + 1, 0);
      return DateTime(last.year, last.month, day > last.day ? last.day : day);
    }
    return DateTime(year, month, day - n * (unit == 'w' ? 7 : 1));
  }

  /// The "no search" value — every field null.
  static const none = CommitSearch();

  final String? grep;
  final String? author;
  final String? touchingContent;
  final DateTime? after;
  final DateTime? before;
  final String? invalidDate;

  /// Unrecognised terms still search messages literally. Explain a likely
  /// filter if that finds nothing, leaving URLs, times and "fix: ..." alone.
  String? get unknownFilter {
    const known = {'author', 'touches', 'content', 'after', 'before'};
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

  bool get isEmpty => this == none;

  @override
  bool operator ==(Object other) =>
      other is CommitSearch &&
      other.grep == grep &&
      other.author == author &&
      other.touchingContent == touchingContent &&
      other.after == after &&
      other.before == before &&
      other.invalidDate == invalidDate;

  @override
  int get hashCode =>
      Object.hash(grep, author, touchingContent, after, before, invalidDate);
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
