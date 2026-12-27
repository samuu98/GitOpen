import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_search_provider.dart';

void main() {
  group('CommitSearch.parse', () {
    test('empty / whitespace yields none', () {
      expect(CommitSearch.parse(''), CommitSearch.none);
      expect(CommitSearch.parse('   '), CommitSearch.none);
      expect(CommitSearch.parse('').isEmpty, isTrue);
    });

    test('bare words become a message grep', () {
      final s = CommitSearch.parse('fix login');
      expect(s.grep, 'fix login');
      expect(s.author, isNull);
      expect(s.touchingContent, isNull);
      expect(s.isEmpty, isFalse);
    });

    test('author: prefix sets author and is removed from grep', () {
      final s = CommitSearch.parse('author:alice');
      expect(s.author, 'alice');
      expect(s.grep, isNull);
    });

    test('touches: and content: prefixes set pickaxe content', () {
      expect(CommitSearch.parse('touches:token').touchingContent, 'token');
      expect(CommitSearch.parse('content:token').touchingContent, 'token');
    });

    test('field prefixes are case-insensitive', () {
      final s = CommitSearch.parse('Author:Bob');
      expect(s.author, 'Bob');
    });

    test('combines message grep with author filter', () {
      final s = CommitSearch.parse('session author:alice');
      expect(s.grep, 'session');
      expect(s.author, 'alice');
    });

    test('a colon with no value is treated as a plain message word', () {
      final s = CommitSearch.parse('author:');
      expect(s.author, isNull);
      expect(s.grep, 'author:');
    });

    test('date filters use local calendar days and combine with words', () {
      final now = DateTime(2024, 5, 31, 16);
      for (final (term, date) in [
        ('today', DateTime(2024, 5, 31)),
        ('yesterday', DateTime(2024, 5, 30)),
        ('7d', DateTime(2024, 5, 24)),
        ('2w', DateTime(2024, 5, 17)),
        ('3m', DateTime(2024, 2, 29)),
      ]) {
        final search = CommitSearch.parse(
          'After:$term before:2026-12-26 author:Ada fix',
          now: now,
        );
        expect(search.after, date);
        expect(search.before, DateTime(2026, 12, 26));
        expect(search.author, 'Ada');
        expect(search.grep, 'fix');
      }
      expect(CommitSearch.parse('after:today').isEmpty, isFalse);
      expect(
        CommitSearch.parse('before:2026-12-26'),
        isNot(CommitSearch.parse('before:2026-12-25')),
      );
    });

    test('rejects missing, impossible and malformed dates', () {
      for (final date in [
        '', '2026-02-29', '2026-13-01', '2026-1-1', '7days', '-3m',
        '999999999999999999999w', '99999m', '0000-01-01', 'later',
      ]) {
        final search = CommitSearch.parse('before:$date');
        expect(search.invalidDate, 'before', reason: date);
        expect(search.isEmpty, isFalse);
      }
    });

    test('value equality and hashCode', () {
      expect(
        CommitSearch.parse('fix author:bob'),
        CommitSearch.parse('fix author:bob'),
      );
      expect(
        CommitSearch.parse('fix author:bob').hashCode,
        CommitSearch.parse('fix author:bob').hashCode,
      );
      expect(
        CommitSearch.parse('fix'),
        isNot(CommitSearch.parse('other')),
      );
    });
  });
}
