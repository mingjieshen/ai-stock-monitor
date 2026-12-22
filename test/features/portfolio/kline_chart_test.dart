import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/presentation/kline_chart.dart';

void main() {
  test('latest-price label avoids the bottom grid label when prices overlap',
      () {
    // Latest price at the very bottom of the visible range: both labels used
    // to clamp to the same y and paint on top of each other.
    const mainHeight = 289.4;
    const lastY = mainHeight;
    final labelY = klineLatestLabelY(lastY: lastY, mainHeight: mainHeight);

    final bottomGridY = (mainHeight * 4 / 4 - 6)
        .clamp(2.0, mainHeight - 12)
        .toDouble();
    // The label is nudged away from the grid label (>= 14px apart).
    expect((labelY - bottomGridY).abs(), greaterThanOrEqualTo(14));
    // And it stays inside the chart.
    expect(labelY, greaterThanOrEqualTo(2));
    expect(labelY, lessThanOrEqualTo(mainHeight - 12));
  });

  test('latest-price label avoids a mid-chart grid label too', () {
    const mainHeight = 289.4;
    // Latest price exactly on the 50% grid line.
    final lastY = mainHeight / 2 + 6;
    final labelY = klineLatestLabelY(lastY: lastY, mainHeight: mainHeight);

    for (var i = 0; i <= 4; i++) {
      final gridY = (mainHeight * i / 4 - 6)
          .clamp(2.0, mainHeight - 12)
          .toDouble();
      expect((labelY - gridY).abs(), greaterThanOrEqualTo(14));
    }
  });

  test('latest-price label keeps its natural position when no collision', () {
    const mainHeight = 289.4;
    // A price a third of the way up the chart, far from any grid line.
    const lastY = 110.0;
    final labelY = klineLatestLabelY(lastY: lastY, mainHeight: mainHeight);
    expect(labelY, closeTo(104.0, 1e-9));
  });
}
