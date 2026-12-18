/// Checks whether a given local time falls within A-share trading sessions.
///
/// Trading sessions are Monday to Friday, 09:15–11:30 and 13:00–15:00.
/// Public-holiday calendars are not handled here.
class TradingHoursChecker {
  TradingHoursChecker._();

  static const int _morningStartMinutes = 9 * 60 + 15; // 09:15
  static const int _morningEndMinutes = 11 * 60 + 30; // 11:30
  static const int _afternoonStartMinutes = 13 * 60; // 13:00
  static const int _afternoonEndMinutes = 15 * 60; // 15:00

  /// Returns `true` when [now] is inside a weekday trading session.
  static bool isTradingTime(DateTime now) {
    final weekday = now.weekday;
    if (weekday == DateTime.saturday || weekday == DateTime.sunday) {
      return false;
    }

    final minutes = now.hour * 60 + now.minute;
    final inMorning =
        minutes >= _morningStartMinutes && minutes <= _morningEndMinutes;
    final inAfternoon =
        minutes >= _afternoonStartMinutes && minutes <= _afternoonEndMinutes;
    return inMorning || inAfternoon;
  }
}
