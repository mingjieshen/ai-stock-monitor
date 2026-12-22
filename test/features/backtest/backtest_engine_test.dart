import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/backtest/domain/backtest_engine.dart';
import 'package:ai_stock_monitor/features/backtest/domain/backtest_strategy.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';

void main() {
  /// Synthetic daily bars: 60 down (10 → 8), 120 up (8 → 14), 70 down
  /// (14 → 10). Guarantees a golden cross in the ascent and a dead cross in
  /// the final descent for a 5/20 MA-cross strategy.
  List<KlineBar> makeBars({int extraUp = 0}) {
    final bars = <KlineBar>[];
    void segment(int count, double start, double end) {
      final startIndex = bars.length;
      for (var i = 0; i < count; i++) {
        final price = start + (end - start) * i / (count - 1);
        final date = DateTime(2025, 1, 1).add(Duration(days: bars.length));
        bars.add(
          KlineBar(
            date: date,
            open: price,
            close: price,
            high: price * 1.01,
            low: price * 0.99,
            volume: 10000,
          ),
        );
      }
      if (startIndex == bars.length) {
        throw StateError('empty segment');
      }
    }

    segment(60, 10, 8);
    segment(120, 8, 14);
    segment(70, 14, 10);
    return bars;
  }

  const maCross = BacktestStrategy(
    buyRules: <StrategyRule>[
      StrategyRule(
        kind: RuleKind.maCross,
        fast: 5,
        slow: 20,
        direction: RuleDirection.golden,
      ),
    ],
    sellRules: <StrategyRule>[
      StrategyRule(
        kind: RuleKind.maCross,
        fast: 5,
        slow: 20,
        direction: RuleDirection.dead,
      ),
    ],
  );

  test('runs a 5/20 MA-cross strategy and round-trips the golden/dead crosses',
      () {
    final bars = makeBars();
    final result = BacktestEngine.run(bars: bars, strategy: maCross);

    expect(result.success, isTrue, reason: result.error);
    final metrics = result.metrics!;
    final buys = result.trades.where((trade) => trade.isBuy).length;
    final sells = result.trades.where((trade) => !trade.isBuy).length;
    expect(buys, greaterThanOrEqualTo(1));
    expect(sells, greaterThanOrEqualTo(1));
    expect(result.trades.first.isBuy, isTrue);
    expect(result.equity.length, bars.length - maCross.warmup + 1);

    // Bought during the ascent and sold during the final descent → profit.
    expect(metrics.totalReturnPct, greaterThan(0));
    expect(metrics.finalEquity, greaterThan(100000));
    expect(metrics.maxDrawdownPct, lessThanOrEqualTo(0));
    expect(metrics.tradeCount, result.trades.length);
    expect(metrics.winRatePct, greaterThanOrEqualTo(0));
    expect(metrics.buyHoldReturnPct, isNot(0));
  });

  test('buy-only strategy holds to the end (no sells)', () {
    final bars = makeBars();
    const buyOnly = BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.maCross,
          fast: 5,
          slow: 20,
          direction: RuleDirection.golden,
        ),
      ],
      sellRules: <StrategyRule>[],
    );
    final result = BacktestEngine.run(bars: bars, strategy: buyOnly);
    expect(result.success, isTrue);
    expect(result.trades.where((trade) => !trade.isBuy), isEmpty);
    // Ends holding, so the final equity is the market value of the position.
    expect(result.equity.last.value, greaterThan(0));
  });

  test('RSI strategy runs without errors on the synthetic data', () {
    const rsiStrategy = BacktestStrategy(
      buyRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.rsi,
          period: 14,
          threshold: 30,
          direction: RuleDirection.below,
        ),
      ],
      sellRules: <StrategyRule>[
        StrategyRule(
          kind: RuleKind.rsi,
          period: 14,
          threshold: 70,
          direction: RuleDirection.above,
        ),
      ],
    );
    final result = BacktestEngine.run(bars: makeBars(), strategy: rsiStrategy);
    expect(result.success, isTrue);
    expect(result.metrics!.totalReturnPct.isFinite, isTrue);
  });

  test('fails gracefully on insufficient data', () {
    final short = makeBars().sublist(0, 20);
    expect(
      BacktestEngine.run(bars: short, strategy: maCross).success,
      isFalse,
    );
  });

  test('result JSON round-trips through fromJson', () {
    final result = BacktestEngine.run(bars: makeBars(), strategy: maCross);
    final decoded = BacktestResult.fromJson(
      jsonDecode(jsonEncode(result.toJson())),
    );
    expect(decoded.success, isTrue);
    expect(decoded.equity.length, result.equity.length);
    expect(decoded.trades.length, result.trades.length);
    expect(
      decoded.metrics!.totalReturnPct,
      closeTo(result.metrics!.totalReturnPct, 1e-9),
    );
    expect(decoded.strategy!.describe(), result.strategy!.describe());
  });

  test('BacktestRunData encodes and decodes with benchmark points', () {
    final result = BacktestEngine.run(bars: makeBars(), strategy: maCross);
    final benchmark = <EquityPoint>[
      EquityPoint(date: DateTime(2025, 1, 1), value: 4000),
      EquityPoint(date: DateTime(2025, 2, 1), value: 4100),
    ];
    final json = BacktestRunData.encode(result, benchmark);
    final decoded = BacktestRunData.decode(json)!;
    expect(decoded.result.success, isTrue);
    expect(decoded.benchmark.length, 2);
    expect(decoded.benchmark.last.value, 4100);
    expect(BacktestRunData.decode('not json'), isNull);
  });
}
