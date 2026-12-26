import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/relative_time.dart';

void main() {
  test('says how long ago in the words of History', () {
    final now = DateTime(2026, 6, 13, 9, 30);
    for (final (date, words) in [
      (DateTime(2026, 6, 13, 9, 45), 'now'),
      (DateTime(2026, 6, 13, 9, 29, 30), 'now'),
      (DateTime(2026, 6, 13, 9, 5), '25 min ago'),
      (DateTime(2026, 6, 13, 7), '2 h ago'),
      (DateTime(2026, 6, 12, 20), '13 h ago'),
      (DateTime(2026, 6, 12, 8), 'yesterday'),
      (DateTime(2026, 6, 11, 23), '2 days ago'),
      (DateTime(2026, 5, 30, 23), '2 weeks ago'),
      (DateTime(2026, 4), '2 months ago'),
      (DateTime(2025, 6, 14), '11 months ago'),
      (DateTime(2025, 6), '1 year ago'),
      (DateTime(2020), '6 years ago'),
    ]) {
      expect(relativeTime(date, now), words, reason: '$date');
    }
  });
}
