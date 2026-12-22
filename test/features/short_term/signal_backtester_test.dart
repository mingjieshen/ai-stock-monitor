import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/short_term/domain/short_term_signal.dart';
import 'package:ai_stock_monitor/features/short_term/domain/signal_backtester.dart';

KlineBar _bar(int day, {required double close}) {
  return KlineBar(
    date: DateTime(2026, 1, 1).add(Duration(days: day)),
    open: close,
    close: close,
    high: close,
    low: close,
    volume: 1000,
  );
}

void main() {
  test(
      'a constant +2%/day uptrend fires 不宜追高 every day after warmup; '
      'every 1-day forward return wins after the 0.15% cost', () {
    var price = 10.0;
    final bars = <KlineBar>[
      for (var i = 0; i < 250; i++) _bar(i, close: price = price * 1.02),
    ];
    final hitRate = const SignalBacktester().run(
      bars,
      ShortTermSignalType.noChase,
    );
    expect(hitRate, isNotNull);
    // Warmup occupies indices 0..39; the last bar has no forward window.
    expect(hitRate!.occurrences, 250 - 40 - 1);
    expect(hitRate.wins, hitRate.occurrences);
    expect(hitRate.winRatePct, closeTo(100.0, 1e-9));
    expect(hitRate.avgReturnPct, closeTo(2.0 - 0.15, 1e-9));
    expect(hitRate.barsScanned, 250);
    expect(hitRate.horizonDays, 1);
  });

  test('trading cost flips a marginal +0.1%/day move into losses', () {
    var price = 10.0;
    final bars = <KlineBar>[
      for (var i = 0; i < 120; i++) _bar(i, close: price = price * 1.001),
    ];
    final hitRate = const SignalBacktester().run(
      bars,
      ShortTermSignalType.noChase,
    );
    expect(hitRate, isNotNull);
    expect(hitRate!.wins, 0);
    expect(hitRate.avgReturnPct, closeTo(0.1 - 0.15, 1e-9));
  });

  test('reports null when occurrences stay below the minimum', () {
    var price = 10.0;
    final bars = <KlineBar>[
      for (var i = 0; i < 120; i++) _bar(i, close: price = price * 1.02),
    ];
    final hitRate = const SignalBacktester(minOccurrences: 999).run(
      bars,
      ShortTermSignalType.noChase,
    );
    expect(hitRate, isNull);
  });

  test('neutral is not backtestable', () {
    final bars = <KlineBar>[
      for (var i = 0; i < 120; i++) _bar(i, close: 5.0),
    ];
    final hitRate = const SignalBacktester().run(
      bars,
      ShortTermSignalType.neutral,
    );
    expect(hitRate, isNull);
  });

  test('the live signal and the backtest share the same rule engine', () {
    var price = 10.0;
    final bars = <KlineBar>[
      for (var i = 0; i < 120; i++) _bar(i, close: price = price * 1.02),
    ];
    final signal = computeShortTermSignal(
      bars,
      backtester: const SignalBacktester(),
    );
    expect(signal, isNotNull);
    expect(signal!.type, ShortTermSignalType.noChase);
    // The attached hit rate matches a direct backtest run.
    expect(
      signal.hitRate?.occurrences,
      const SignalBacktester().run(bars, ShortTermSignalType.noChase)
          ?.occurrences,
    );
  });
}
