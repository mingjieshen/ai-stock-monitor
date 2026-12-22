import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/short_term/domain/technical_indicators.dart';

KlineBar _bar(int day, {required double close, double? open}) {
  return KlineBar(
    date: DateTime(2026, 1, 1).add(Duration(days: day)),
    open: open ?? close,
    close: close,
    high: close,
    low: close,
    volume: 1000,
  );
}

List<KlineBar> _trend({required bool rising, int count = 80}) {
  return <KlineBar>[
    for (var i = 0; i < count; i++)
      _bar(
        i,
        close: rising ? 10.0 + i * 0.2 : 100.0 - i * 0.5,
      ),
  ];
}

void main() {
  test('RSI is 100 for a pure uptrend, 0 for a pure downtrend, 50 for flat',
      () {
    final up = IndicatorSeries.compute(_trend(rising: true));
    expect(up.rsi[30], closeTo(100.0, 1e-9));

    final down = IndicatorSeries.compute(_trend(rising: false));
    expect(down.rsi[30], closeTo(0.0, 1e-9));

    final flat = IndicatorSeries.compute(<KlineBar>[
      for (var i = 0; i < 30; i++) _bar(i, close: 5.0),
    ]);
    expect(flat.rsi[20], closeTo(50.0, 1e-9));
  });

  test('KDJ stays at 50 on a flat series', () {
    final series = IndicatorSeries.compute(<KlineBar>[
      for (var i = 0; i < 40; i++) _bar(i, close: 5.0),
    ]);
    expect(series.kdjK[20], closeTo(50.0, 1e-6));
    expect(series.kdjD[20], closeTo(50.0, 1e-6));
    expect(series.kdjJ[20], closeTo(50.0, 1e-6));
  });

  test('MACD DIF is positive in an uptrend and negative in a downtrend', () {
    final up = IndicatorSeries.compute(_trend(rising: true));
    expect(up.macdDif[50], isNotNull);
    expect(up.macdDif[50]!, greaterThan(0));

    final down = IndicatorSeries.compute(_trend(rising: false));
    expect(down.macdDif[50]!, lessThan(0));
  });

  test('Bollinger bands collapse onto the mean for a constant series', () {
    final series = IndicatorSeries.compute(<KlineBar>[
      for (var i = 0; i < 30; i++) _bar(i, close: 5.0),
    ]);
    expect(series.bollMid[25], closeTo(5.0, 1e-9));
    expect(series.bollUp[25], closeTo(5.0, 1e-9));
    expect(series.bollDn[25], closeTo(5.0, 1e-9));
  });

  test('indicators warm up by index 40 (MACD DEA needs the most history)', () {
    final series = IndicatorSeries.compute(_trend(rising: true, count: 100));
    for (var t = IndicatorSeries.warmupStart; t < 100; t++) {
      expect(series.rsi[t], isNotNull);
      expect(series.kdjK[t], isNotNull);
      expect(series.macdDea[t], isNotNull);
      expect(series.bollMid[t], isNotNull);
      expect(series.ma20[t], isNotNull);
    }
  });
}
