import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/short_term/domain/short_term_signal.dart';

KlineBar _bar(
  int day, {
  required double close,
  double? open,
  double? high,
  double? low,
}) {
  return KlineBar(
    date: DateTime(2026, 1, 1).add(Duration(days: day)),
    open: open ?? close,
    close: close,
    high: high ?? close,
    low: low ?? close,
    volume: 1000,
  );
}

/// 56 flat days at 10, then a three-day slide to 8.2 and a strong up-day.
/// (60 bars in total — the minimum required for a signal.)
List<KlineBar> _slideThenBounce() {
  final bars = <KlineBar>[
    for (var i = 0; i < 56; i++) _bar(i, close: 10.0),
    _bar(56, close: 9.0),
    _bar(57, close: 8.5),
    _bar(58, close: 8.2),
    _bar(59, open: 8.2, close: 10.0, high: 10.1, low: 8.1),
  ];
  return bars;
}

void main() {
  test('a stretched uptrend signals 不宜追高', () {
    // Explicit +2%/day compounding: RSI6 saturates at 100 (≥ 75).
    var price = 10.0;
    final rising = <KlineBar>[
      for (var i = 0; i < 80; i++)
        _bar(i, close: price = price * 1.02),
    ];
    final signal = computeShortTermSignal(rising);
    expect(signal, isNotNull);
    expect(signal!.type, ShortTermSignalType.noChase);
  });

  test('an up-day in deep oversold territory signals 超卖反弹观察', () {
    final bars = <KlineBar>[];
    var price = 100.0;
    for (var i = 0; i < 59; i++) {
      bars.add(_bar(i, close: price = price * 0.97));
    }
    // Final day: closes up off the lows (阳线).
    bars.add(_bar(59, open: price * 0.99, close: price * 1.005));
    final signal = computeShortTermSignal(bars);
    expect(signal, isNotNull);
    expect(signal!.type, ShortTermSignalType.oversoldBounceWatch);
  });

  test('a low-position KDJ golden cross above the 5-day line signals 短线试仓',
      () {
    final signal = computeShortTermSignal(_slideThenBounce());
    expect(signal, isNotNull);
    expect(signal!.type, ShortTermSignalType.trialEntry);
  });

  test('a flat series has no signal (中性观望)', () {
    final signal = computeShortTermSignal(<KlineBar>[
      for (var i = 0; i < 80; i++) _bar(i, close: 5.0),
    ]);
    expect(signal, isNotNull);
    expect(signal!.type, ShortTermSignalType.neutral);
  });

  test('support/resistance come from the 20-day low/high', () {
    final bars = <KlineBar>[
      for (var i = 0; i < 79; i++) _bar(i, close: 10.0),
      _bar(79, open: 9.0, close: 12.0, high: 12.0, low: 9.0),
    ];
    final signal = computeShortTermSignal(bars);
    expect(signal, isNotNull);
    expect(signal!.support, closeTo(9.0, 1e-9));
    expect(signal.resistance, closeTo(12.0, 1e-9));
  });

  test('returns null when there are fewer than 60 bars', () {
    final signal = computeShortTermSignal(<KlineBar>[
      for (var i = 0; i < 59; i++) _bar(i, close: 5.0),
    ]);
    expect(signal, isNull);
  });
}
