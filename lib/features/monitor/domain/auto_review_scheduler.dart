/// Pure scheduling logic for the daily auto review.
///
/// Runs once per day when the current time reaches the scheduled `HH:mm`
/// time. Weekends never run (no trading session to review).
class AutoReviewScheduler {
  /// Whether the auto review should run now.
  static bool shouldRun({
    required DateTime now,
    required bool enabled,
    required String scheduledTime,
    required String? lastRunDate,
  }) {
    if (!enabled) {
      return false;
    }
    if (now.weekday == DateTime.saturday || now.weekday == DateTime.sunday) {
      return false;
    }
    final minutes = parseHhMm(scheduledTime);
    if (minutes == null) {
      return false;
    }
    final nowMinutes = now.hour * 60 + now.minute;
    if (nowMinutes < minutes) {
      return false;
    }
    final today = formatDate(now);
    return lastRunDate != today;
  }

  /// Parses `HH:mm` into minutes since midnight, or `null` when malformed.
  static int? parseHhMm(String raw) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(raw.trim());
    if (match == null) {
      return null;
    }
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    if (hour == null || minute == null || hour > 23 || minute > 59) {
      return null;
    }
    return hour * 60 + minute;
  }

  /// Formats [date] as `yyyy-MM-dd`.
  static String formatDate(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }
}
