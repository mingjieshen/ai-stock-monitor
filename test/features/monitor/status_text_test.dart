import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/monitor/services/background_monitor_service.dart';

void main() {
  group('BackgroundMonitorService.statusTextFor', () {
    const config = MonitorConfig(intervalMinutes: 15, onlyTradingHours: true);

    test('shows watching text while the next check stays in trading hours', () {
      // 09:15 trading start, next check 09:30 → still trading.
      final text = BackgroundMonitorService.statusTextFor(
        config,
        DateTime(2026, 12, 18, 9, 15),
        DateTime(2026, 12, 18, 9, 30),
      );
      expect(text, contains('正在盯盘'));
      expect(text, contains('09:30'));
    });

    test('switches to off-hours text at the close', () {
      // 14:46 close cycle, next check 15:01 → after 15:00 close.
      final text = BackgroundMonitorService.statusTextFor(
        config,
        DateTime(2026, 12, 18, 14, 46),
        DateTime(2026, 12, 18, 15, 1),
      );
      expect(text, contains('休市'));
    });

    test('switches to off-hours text over the lunch break', () {
      // 11:30, next check 11:45 → lunch break.
      final text = BackgroundMonitorService.statusTextFor(
        config,
        DateTime(2026, 12, 18, 11, 30),
        DateTime(2026, 12, 18, 11, 45),
      );
      expect(text, contains('休市'));
    });

    test('always shows watching text when onlyTradingHours is off', () {
      const alwaysOn = MonitorConfig(
        intervalMinutes: 15,
        onlyTradingHours: false,
      );
      final text = BackgroundMonitorService.statusTextFor(
        alwaysOn,
        DateTime(2026, 12, 19, 22, 0), // Saturday night
        DateTime(2026, 12, 19, 22, 15),
      );
      expect(text, contains('正在盯盘'));
    });
  });
}
