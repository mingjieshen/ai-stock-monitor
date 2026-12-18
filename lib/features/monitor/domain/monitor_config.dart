/// Thresholds and polling settings for the intraday monitor.
class MonitorConfig {
  const MonitorConfig({
    this.intervalMinutes = 15,
    this.onlyTradingHours = true,
    this.rapidMoveThresholdPct = 1.5,
    this.dailyMoveThresholdPct = 3.0,
    this.takeProfitPct = 12.0,
    this.stopLossPct = -8.0,
  });

  /// Polling interval in minutes; also shown in rapid-move alert messages.
  final int intervalMinutes;

  /// Whether polling is restricted to A-share trading sessions.
  final bool onlyTradingHours;

  /// Percentage move between two consecutive snapshots that triggers a
  /// rapid surge/drop alert (e.g. `1.5` means ±1.5%).
  final double rapidMoveThresholdPct;

  /// Absolute intraday change percentage that triggers a daily surge/drop
  /// alert (e.g. `3.0` means ±3%).
  final double dailyMoveThresholdPct;

  /// Position profit percentage against cost that triggers a take-profit
  /// alert (e.g. `12.0` means +12%).
  final double takeProfitPct;

  /// Position loss percentage against cost that triggers a stop-loss alert
  /// (e.g. `-8.0` means -8%).
  final double stopLossPct;
}
