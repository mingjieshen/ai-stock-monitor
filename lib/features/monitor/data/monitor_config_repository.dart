import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/monitor_config.dart';

/// Persists [MonitorConfig] (polling interval, trading-hours switch and alert
/// thresholds) in `shared_preferences`.
///
/// Every platform channel call is wrapped in `try/catch`: reads fall back to
/// [MonitorConfig] defaults when storage is unavailable or a stored value is
/// invalid, and writes are ignored on failure. This keeps widget tests and
/// desktop runs from ever crashing on a missing plugin implementation.
class MonitorConfigRepository {
  MonitorConfigRepository({
    Future<SharedPreferences> Function()? preferencesLoader,
  }) : _preferencesLoader = preferencesLoader ?? SharedPreferences.getInstance;

  static const String intervalMinutesKey = 'monitor_interval_minutes';
  static const String onlyTradingHoursKey = 'monitor_only_trading_hours';
  static const String rapidMoveThresholdPctKey =
      'monitor_rapid_move_threshold_pct';
  static const String dailyMoveThresholdPctKey =
      'monitor_daily_move_threshold_pct';
  static const String takeProfitPctKey = 'monitor_take_profit_pct';
  static const String stopLossPctKey = 'monitor_stop_loss_pct';

  /// Polling intervals offered by the settings screen (in minutes).
  static const List<int> allowedIntervals = <int>[5, 15, 30, 60];

  final Future<SharedPreferences> Function() _preferencesLoader;

  /// Loads the persisted monitor config, falling back to defaults for missing,
  /// malformed or out-of-range values.
  Future<MonitorConfig> loadConfig() async {
    const defaults = MonitorConfig();
    try {
      final prefs = await _preferencesLoader();
      return MonitorConfig(
        intervalMinutes: _readInterval(prefs, defaults.intervalMinutes),
        onlyTradingHours:
            prefs.getBool(onlyTradingHoursKey) ?? defaults.onlyTradingHours,
        rapidMoveThresholdPct: _readPositiveDouble(
          prefs,
          rapidMoveThresholdPctKey,
          defaults.rapidMoveThresholdPct,
        ),
        dailyMoveThresholdPct: _readPositiveDouble(
          prefs,
          dailyMoveThresholdPctKey,
          defaults.dailyMoveThresholdPct,
        ),
        takeProfitPct: _readPositiveDouble(
          prefs,
          takeProfitPctKey,
          defaults.takeProfitPct,
        ),
        stopLossPct: _readNegativeDouble(
          prefs,
          stopLossPctKey,
          defaults.stopLossPct,
        ),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'MonitorConfigRepository.loadConfig failed: $error\n$stackTrace',
      );
      return defaults;
    }
  }

  /// Persists [config]. Never throws; storage failures are only logged.
  Future<void> saveConfig(MonitorConfig config) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setInt(intervalMinutesKey, config.intervalMinutes);
      await prefs.setBool(onlyTradingHoursKey, config.onlyTradingHours);
      await prefs.setDouble(
        rapidMoveThresholdPctKey,
        config.rapidMoveThresholdPct,
      );
      await prefs.setDouble(
        dailyMoveThresholdPctKey,
        config.dailyMoveThresholdPct,
      );
      await prefs.setDouble(takeProfitPctKey, config.takeProfitPct);
      await prefs.setDouble(stopLossPctKey, config.stopLossPct);
    } catch (error, stackTrace) {
      debugPrint(
        'MonitorConfigRepository.saveConfig failed: $error\n$stackTrace',
      );
    }
  }

  static int _readInterval(SharedPreferences prefs, int fallback) {
    final value = prefs.getInt(intervalMinutesKey);
    if (value == null || !allowedIntervals.contains(value)) {
      return fallback;
    }
    return value;
  }

  static double _readPositiveDouble(
    SharedPreferences prefs,
    String key,
    double fallback,
  ) {
    final value = prefs.getDouble(key);
    if (value == null || !value.isFinite || value <= 0) {
      return fallback;
    }
    return value;
  }

  static double _readNegativeDouble(
    SharedPreferences prefs,
    String key,
    double fallback,
  ) {
    final value = prefs.getDouble(key);
    if (value == null || !value.isFinite || value >= 0) {
      return fallback;
    }
    return value;
  }
}
