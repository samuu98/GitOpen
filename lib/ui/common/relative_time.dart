/// How long ago [when] was, in the words of History: "now", "2 h ago",
/// "yesterday", "3 days ago". Anything in the future (another computer's
/// clock) counts as now.
String relativeTime(DateTime when, DateTime now) {
  final then = when.toLocal();
  final today = now.toLocal();
  final elapsed = today.difference(then);
  if (elapsed.inMinutes < 1) return 'now';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes} min ago';
  if (elapsed.inDays < 1) return '${elapsed.inHours} h ago';
  // Calendar days: two evenings ago is "2 days ago" from the morning on.
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(then.year, then.month, then.day)).inDays;
  if (days < 2) return 'yesterday';
  if (days < 14) return '$days days ago';
  if (days < 60) return '${days ~/ 7} weeks ago';
  if (days < 365) return '${days ~/ 30.44} months ago';
  final years = days ~/ 365;
  return years == 1 ? '1 year ago' : '$years years ago';
}
