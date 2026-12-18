import 'package:flutter_test/flutter_test.dart';
import 'package:ai_stock_monitor/core/utils/trading_hours_checker.dart';

void main() {
  test('identifies A-share trading sessions accurately', () {
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 18, 10, 0)), isTrue);  // 周五早盘
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 18, 12, 15)), isFalse); // 周五午休
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 18, 14, 30)), isTrue);  // 周五尾盘
    expect(TradingHoursChecker.isTradingTime(DateTime(2026, 12, 19, 10, 0)), isFalse); // 周六休市
  });
}
