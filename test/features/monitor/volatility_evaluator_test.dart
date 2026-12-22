import 'package:flutter_test/flutter_test.dart';
import 'package:ai_stock_monitor/features/monitor/domain/alert_event.dart';
import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/monitor/domain/volatility_evaluator.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';

void main() {
  test('triggers rapidDrop when 15-min price drops >= 1.5% compared to previous snapshot', () {
    final evaluator = VolatilityEvaluator();
    final holding = Holding(
      fullSymbol: 'sh515400',
      code: '515400',
      name: '大数据ETF',
      shares: 4000,
      costPrice: 0.74,
      createdAt: DateTime.now(),
    );
    final prev = StockQuote(
      fullSymbol: 'sh515400',
      code: '515400',
      name: '大数据ETF',
      currentPrice: 0.750,
      prevClose: 0.745,
      openPrice: 0.745,
      highPrice: 0.752,
      lowPrice: 0.745,
      changePercent: 0.67,
      updatedAt: DateTime.now(),
    );
    final curr = StockQuote(
      fullSymbol: 'sh515400',
      code: '515400',
      name: '大数据ETF',
      currentPrice: 0.735,
      prevClose: 0.745,
      openPrice: 0.745,
      highPrice: 0.752,
      lowPrice: 0.735,
      changePercent: -1.34,
      updatedAt: DateTime.now(),
    );

    final alerts = evaluator.evaluate(
      holding: holding,
      currentQuote: curr,
      previousSnapshotQuote: prev,
      config: const MonitorConfig(),
      tradingDate: '2026-12-18',
    );
    expect(
      alerts.map((a) => a.type),
      contains(AlertType.rapidDrop),
    ); // (0.735 - 0.750)/0.750 = -2.0%
  });

  test('suppresses duplicate dailyDrop alert at same tier but fires again when drop deepens by another 2%', () {
    final evaluator = VolatilityEvaluator();
    final holding = Holding(
      fullSymbol: 'sz300454',
      code: '300454',
      name: '深信服',
      shares: 100,
      createdAt: DateTime.now(),
    );
    final quote1 = StockQuote(
      fullSymbol: 'sz300454',
      code: '300454',
      name: '深信服',
      currentPrice: 139.34,
      prevClose: 143.95,
      openPrice: 143.95,
      highPrice: 143.95,
      lowPrice: 139.34,
      changePercent: -3.20,
      updatedAt: DateTime.now(),
    );
    final quote2 = StockQuote(
      fullSymbol: 'sz300454',
      code: '300454',
      name: '深信服',
      currentPrice: 139.48,
      prevClose: 143.95,
      openPrice: 143.95,
      highPrice: 143.95,
      lowPrice: 139.34,
      changePercent: -3.10,
      updatedAt: DateTime.now(),
    );
    final quote3 = StockQuote(
      fullSymbol: 'sz300454',
      code: '300454',
      name: '深信服',
      currentPrice: 136.46,
      prevClose: 143.95,
      openPrice: 143.95,
      highPrice: 143.95,
      lowPrice: 136.46,
      changePercent: -5.20,
      updatedAt: DateTime.now(),
    );

    expect(
      evaluator.evaluate(
        holding: holding,
        currentQuote: quote1,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      ),
      isNotEmpty,
    );
    expect(
      evaluator.evaluate(
        holding: holding,
        currentQuote: quote2,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      ),
      isEmpty,
    ); // 同档冷却拦截
    expect(
      evaluator.evaluate(
        holding: holding,
        currentQuote: quote3,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      ),
      isNotEmpty,
    ); // 升级至 -5% 档位重新触发
  });

  group('additional boundary coverage', () {
    test('zero price or zero prevClose produces no rise/fall alerts and no NaN/Infinity', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding();

      final prev = _quote(currentPrice: 10.0, prevClose: 10.0);
      final zeroQuote = _quote(currentPrice: 0, prevClose: 0, changePercent: 0);
      final fromZero = evaluator.evaluate(
        holding: holding,
        currentQuote: zeroQuote,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(fromZero, isEmpty);

      // currentPrice == 0 with a drop-looking changePercent must still be ignored.
      final zeroPriceDrop = _quote(
        currentPrice: 0,
        prevClose: 10.0,
        changePercent: -10.0,
      );
      final fromZeroPriceDrop = evaluator.evaluate(
        holding: holding,
        currentQuote: zeroPriceDrop,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(fromZeroPriceDrop, isEmpty);

      // prevClose == 0 must suppress daily alerts.
      final zeroPrevClose = _quote(
        currentPrice: 10.0,
        prevClose: 0,
        changePercent: 8.0,
      );
      final fromZeroPrevClose = evaluator.evaluate(
        holding: holding,
        currentQuote: zeroPrevClose,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(fromZeroPrevClose, isEmpty);

      // Previous snapshot price 0 must suppress the rapid-move comparison.
      final current = _quote(currentPrice: 10.0, prevClose: 10.0);
      final zeroSnapshot = _quote(currentPrice: 0, prevClose: 10.0);
      final fromZeroSnapshot = evaluator.evaluate(
        holding: holding,
        currentQuote: current,
        previousSnapshotQuote: zeroSnapshot,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(fromZeroSnapshot, isEmpty);
    });

    test('non-finite inputs are skipped without producing NaN or Infinity', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(costPrice: 10.0);
      final nanQuote = StockQuote(
        fullSymbol: holding.fullSymbol,
        code: holding.code,
        name: holding.name,
        currentPrice: double.nan,
        prevClose: double.nan,
        openPrice: 0,
        highPrice: 0,
        lowPrice: 0,
        changePercent: double.nan,
        iopvPremiumRate: double.infinity,
        updatedAt: DateTime(2026, 12, 18, 10, 30),
      );
      final nanPrev = StockQuote(
        fullSymbol: holding.fullSymbol,
        code: holding.code,
        name: holding.name,
        currentPrice: double.nan,
        prevClose: double.nan,
        openPrice: 0,
        highPrice: 0,
        lowPrice: 0,
        changePercent: double.nan,
        updatedAt: DateTime(2026, 12, 18, 10, 15),
      );
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: nanQuote,
          previousSnapshotQuote: nanPrev,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      // Valid prices, but non-finite changePercent / premium rate.
      final badIndicators = _quote(
        currentPrice: 10.0,
        prevClose: 10.0,
        changePercent: double.negativeInfinity,
        iopvPremiumRate: double.nan,
      );
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: badIndicators,
          previousSnapshotQuote: _quote(currentPrice: 10.0, prevClose: 10.0),
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );
    });

    test('null previous snapshot skips rapid move but still evaluates daily, cost and premium rules', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        costPrice: 10.0,
      );
      final quote = _quote(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        currentPrice: 11.2,
        prevClose: 10.0,
        changePercent: 12.0,
        iopvPremiumRate: 1.2,
      );

      final alerts = evaluator.evaluate(
        holding: holding,
        currentQuote: quote,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );

      expect(alerts.map((a) => a.type).toList(), [
        AlertType.dailySurge,
        AlertType.takeProfit,
        AlertType.etfPremiumHigh,
      ]);

      // With nothing else triggered, a missing snapshot yields no alerts and no crash.
      final quietHolding = _holding(
        fullSymbol: 'sh600000',
        code: '600000',
        name: '浦发银行',
      );
      final quietQuote = _quote(
        fullSymbol: 'sh600000',
        code: '600000',
        name: '浦发银行',
        currentPrice: 10.0,
        prevClose: 10.0,
      );
      expect(
        evaluator.evaluate(
          holding: quietHolding,
          currentQuote: quietQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );
    });

    test('takeProfit fires at +12% and stopLoss at -8% against costPrice', () {
      final evaluator = VolatilityEvaluator();
      final takeHolding = _holding(
        fullSymbol: 'sh600000',
        code: '600000',
        name: '浦发银行',
        costPrice: 10.0,
      );
      final takeQuote = _quote(
        fullSymbol: 'sh600000',
        code: '600000',
        name: '浦发银行',
        currentPrice: 11.2,
        prevClose: 11.2,
      );
      final takeAlerts = evaluator.evaluate(
        holding: takeHolding,
        currentQuote: takeQuote,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(takeAlerts.map((a) => a.type), [AlertType.takeProfit]);
      expect(takeAlerts.single.tier, 0);
      expect(takeAlerts.single.severity, AlertSeverity.info);
      expect(takeAlerts.single.message, contains('止盈'));
      expect(takeAlerts.single.message, contains('+12.00%'));

      final stopHolding = _holding(
        fullSymbol: 'sz000001',
        code: '000001',
        name: '平安银行',
        costPrice: 10.0,
      );
      final stopQuote = _quote(
        fullSymbol: 'sz000001',
        code: '000001',
        name: '平安银行',
        currentPrice: 9.2,
        prevClose: 9.2,
      );
      final stopAlerts = evaluator.evaluate(
        holding: stopHolding,
        currentQuote: stopQuote,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(stopAlerts.map((a) => a.type), [AlertType.stopLoss]);
      expect(stopAlerts.single.tier, 0);
      expect(stopAlerts.single.severity, AlertSeverity.critical);
      expect(stopAlerts.single.message, contains('止损'));
      expect(stopAlerts.single.message, contains('-8.00%'));
    });

    test('takeProfit/stopLoss stay silent below thresholds or without a valid costPrice', () {
      final evaluator = VolatilityEvaluator();

      final belowTake = _holding(
        fullSymbol: 'sh600001',
        code: '600001',
        name: '测试A',
        costPrice: 10.0,
      );
      final belowTakeQuote = _quote(
        fullSymbol: 'sh600001',
        code: '600001',
        name: '测试A',
        currentPrice: 11.19,
        prevClose: 11.19,
      );
      expect(
        evaluator.evaluate(
          holding: belowTake,
          currentQuote: belowTakeQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      final belowStop = _holding(
        fullSymbol: 'sh600002',
        code: '600002',
        name: '测试B',
        costPrice: 10.0,
      );
      final belowStopQuote = _quote(
        fullSymbol: 'sh600002',
        code: '600002',
        name: '测试B',
        currentPrice: 9.21,
        prevClose: 9.21,
      );
      expect(
        evaluator.evaluate(
          holding: belowStop,
          currentQuote: belowStopQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      final noCost = _holding(
        fullSymbol: 'sh600003',
        code: '600003',
        name: '测试C',
      );
      final noCostQuote = _quote(
        fullSymbol: 'sh600003',
        code: '600003',
        name: '测试C',
        currentPrice: 11.2,
        prevClose: 11.2,
      );
      expect(
        evaluator.evaluate(
          holding: noCost,
          currentQuote: noCostQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      final zeroCost = _holding(
        fullSymbol: 'sh600004',
        code: '600004',
        name: '测试D',
        costPrice: 0,
      );
      final zeroCostQuote = _quote(
        fullSymbol: 'sh600004',
        code: '600004',
        name: '测试D',
        currentPrice: 11.2,
        prevClose: 11.2,
      );
      expect(
        evaluator.evaluate(
          holding: zeroCost,
          currentQuote: zeroCostQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );
    });

    test('etfPremiumHigh fires at >= 0.8 and ignores null or lower rates', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
      );
      final highQuote = _quote(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        currentPrice: 7.35,
        prevClose: 7.35,
        iopvPremiumRate: 0.8,
      );
      final alerts = evaluator.evaluate(
        holding: holding,
        currentQuote: highQuote,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(alerts.map((a) => a.type), [AlertType.etfPremiumHigh]);
      expect(alerts.single.tier, 0);
      expect(alerts.single.severity, AlertSeverity.warning);
      expect(alerts.single.message, contains('0.80%'));

      final lowQuote = _quote(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        currentPrice: 7.35,
        prevClose: 7.35,
        iopvPremiumRate: 0.79,
      );
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: lowQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      final nullQuote = _quote(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        currentPrice: 7.35,
        prevClose: 7.35,
      );
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: nullQuote,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );
    });

    test('rapidDrop message matches the Chinese human-readable format', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
      );
      final prev = _quote(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        currentPrice: 7.5,
        prevClose: 7.4,
      );
      final curr = _quote(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        currentPrice: 7.35,
        prevClose: 7.4,
        changePercent: -0.68,
      );
      final alerts = evaluator.evaluate(
        holding: holding,
        currentQuote: curr,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(alerts.map((a) => a.type), [AlertType.rapidDrop]);
      expect(alerts.single.fullSymbol, 'sh518880');
      expect(alerts.single.name, '黄金ETF华安');
      expect(alerts.single.tier, 1);
      expect(alerts.single.createdAt, isA<DateTime>());
      expect(alerts.single.message, '黄金ETF华安(518880) 15分钟内急跌 -2.00%，现价 7.350');
    });

    test(
      'rapidSurge fires at +1.5% and re-fires only after a tier upgrade',
      () {
        final evaluator = VolatilityEvaluator();
        final holding = _holding(
          fullSymbol: 'sh510300',
          code: '510300',
          name: '沪深300ETF',
        );
        StockQuote quoteAt(double price) => _quote(
          fullSymbol: 'sh510300',
          code: '510300',
          name: '沪深300ETF',
          currentPrice: price,
          prevClose: 10.0,
        );

        // +2.0% vs previous snapshot => rapidSurge tier 1.
        final first = evaluator.evaluate(
          holding: holding,
          currentQuote: quoteAt(10.2),
          previousSnapshotQuote: quoteAt(10.0),
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        );
        expect(first.map((a) => a.type), [AlertType.rapidSurge]);
        expect(first.single.tier, 1);
        expect(first.single.message, contains('急涨 +2.00%'));

        // +3.0%: still tier 1 => suppressed.
        expect(
          evaluator.evaluate(
            holding: holding,
            currentQuote: quoteAt(10.3),
            previousSnapshotQuote: quoteAt(10.0),
            config: const MonitorConfig(),
            tradingDate: '2026-12-18',
          ),
          isEmpty,
        );

        // +5.0%: tier 2 => fires again.
        final upgraded = evaluator.evaluate(
          holding: holding,
          currentQuote: quoteAt(10.5),
          previousSnapshotQuote: quoteAt(10.0),
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        );
        expect(upgraded.map((a) => a.type), [AlertType.rapidSurge]);
        expect(upgraded.single.tier, 2);
        expect(upgraded.single.message, contains('急涨 +5.00%'));

        // +4.0% (tier 2 again) => suppressed; never downgrades.
        expect(
          evaluator.evaluate(
            holding: holding,
            currentQuote: quoteAt(10.4),
            previousSnapshotQuote: quoteAt(10.0),
            config: const MonitorConfig(),
            tradingDate: '2026-12-18',
          ),
          isEmpty,
        );
      },
    );

    test('does not fire rapid move below the 1.5% threshold', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(
        fullSymbol: 'sh510300',
        code: '510300',
        name: '沪深300ETF',
      );
      final prev = _quote(
        fullSymbol: 'sh510300',
        code: '510300',
        name: '沪深300ETF',
        currentPrice: 10.0,
        prevClose: 10.0,
      );
      final curr = _quote(
        fullSymbol: 'sh510300',
        code: '510300',
        name: '沪深300ETF',
        currentPrice: 10.14,
        prevClose: 10.0,
      );
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: curr,
          previousSnapshotQuote: prev,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );
    });

    test('rapidDrop and dailyDrop deduplicate independently, never duplicate in one pass, and reset on a new trading date', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(
        fullSymbol: 'sz300750',
        code: '300750',
        name: '宁德时代',
      );
      final prev = _quote(
        fullSymbol: 'sz300750',
        code: '300750',
        name: '宁德时代',
        currentPrice: 10.0,
        prevClose: 10.0,
      );
      final curr = _quote(
        fullSymbol: 'sz300750',
        code: '300750',
        name: '宁德时代',
        currentPrice: 9.7,
        prevClose: 10.0,
        changePercent: -3.0,
      );

      final first = evaluator.evaluate(
        holding: holding,
        currentQuote: curr,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      expect(first.map((a) => a.type).toList(), [
        AlertType.rapidDrop,
        AlertType.dailyDrop,
      ]);
      expect(first.map((a) => a.type).toSet().length, first.length);
      expect(first.every((a) => a.tier == 1), isTrue);
      expect(first.first.message, '宁德时代(300750) 15分钟内急跌 -3.00%，现价 9.700');
      expect(first.last.message, '宁德时代(300750) 今日累计下跌 -3.00%，现价 9.700');

      // Same quote again on the same day: both keys are cooled down.
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: curr,
          previousSnapshotQuote: prev,
          config: const MonitorConfig(),
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      // A new trading date uses fresh cooldown keys, so alerts fire again.
      final nextDay = evaluator.evaluate(
        holding: holding,
        currentQuote: curr,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(),
        tradingDate: '2026-12-19',
      );
      expect(nextDay.map((a) => a.type).toList(), [
        AlertType.rapidDrop,
        AlertType.dailyDrop,
      ]);
    });

    test('cooldown state is isolated per symbol', () {
      final evaluator = VolatilityEvaluator();
      final holdingA = _holding(
        fullSymbol: 'sz000001',
        code: '000001',
        name: '平安银行',
      );
      final holdingB = _holding(
        fullSymbol: 'sz000002',
        code: '000002',
        name: '万科A',
      );
      StockQuote quoteFor(Holding h) => _quote(
        fullSymbol: h.fullSymbol,
        code: h.code,
        name: h.name,
        currentPrice: 9.7,
        prevClose: 10.0,
        changePercent: -3.0,
      );

      final alertsA = evaluator.evaluate(
        holding: holdingA,
        currentQuote: quoteFor(holdingA),
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );
      final alertsB = evaluator.evaluate(
        holding: holdingB,
        currentQuote: quoteFor(holdingB),
        config: const MonitorConfig(),
        tradingDate: '2026-12-18',
      );

      expect(alertsA.map((a) => a.type), [AlertType.dailyDrop]);
      expect(alertsB.map((a) => a.type), [AlertType.dailyDrop]);
    });

    test('respects custom thresholds and interval from MonitorConfig', () {
      final evaluator = VolatilityEvaluator();
      final holding = _holding(
        fullSymbol: 'sh510300',
        code: '510300',
        name: '沪深300ETF',
      );
      final prev = _quote(
        fullSymbol: 'sh510300',
        code: '510300',
        name: '沪深300ETF',
        currentPrice: 10.0,
        prevClose: 10.0,
      );
      final curr = _quote(
        fullSymbol: 'sh510300',
        code: '510300',
        name: '沪深300ETF',
        currentPrice: 10.2,
        prevClose: 10.0,
        changePercent: 2.0,
      );

      // Stricter thresholds keep the 2% move quiet.
      const strict = MonitorConfig(
        intervalMinutes: 5,
        rapidMoveThresholdPct: 2.5,
        dailyMoveThresholdPct: 5.0,
      );
      expect(
        evaluator.evaluate(
          holding: holding,
          currentQuote: curr,
          previousSnapshotQuote: prev,
          config: strict,
          tradingDate: '2026-12-18',
        ),
        isEmpty,
      );

      // A custom interval is reflected in the message.
      final alerts = evaluator.evaluate(
        holding: holding,
        currentQuote: curr,
        previousSnapshotQuote: prev,
        config: const MonitorConfig(intervalMinutes: 5),
        tradingDate: '2026-12-18',
      );
      expect(alerts.map((a) => a.type), [AlertType.rapidSurge]);
      expect(alerts.single.message, contains('5分钟内急涨 +2.00%'));
    });
  });

  test('restored cooldown table prevents re-firing after a service restart', () {
    final evaluator = VolatilityEvaluator();
    final holding = _holding(costPrice: 1.0);
    final quote = _quote(
      currentPrice: 1.06,
      prevClose: 1.0,
      changePercent: 6.0,
    );

    final first = evaluator.evaluate(
      holding: holding,
      currentQuote: quote,
      config: const MonitorConfig(),
      tradingDate: '2026-12-18',
    );
    expect(first, isNotEmpty); // dailySurge (6% >= 3%) fired in the old isolate

    // Simulate a service restart: a fresh evaluator rebuilt from the
    // persisted cooldown table must not re-emit the same alert.
    final restored = VolatilityEvaluator(
      initialHighestTiers: evaluator.highestTierByKeySnapshot,
    );
    final second = restored.evaluate(
      holding: holding,
      currentQuote: quote,
      config: const MonitorConfig(),
      tradingDate: '2026-12-18',
    );
    expect(second, isEmpty);
  });
}

Holding _holding({
  String fullSymbol = 'sh515400',
  String code = '515400',
  String name = '大数据ETF',
  double? costPrice,
}) {
  return Holding(
    fullSymbol: fullSymbol,
    code: code,
    name: name,
    shares: 100,
    costPrice: costPrice,
    createdAt: DateTime(2026, 12, 18, 9, 30),
  );
}

StockQuote _quote({
  String fullSymbol = 'sh515400',
  String code = '515400',
  String name = '大数据ETF',
  double currentPrice = 1.0,
  double? prevClose,
  double changePercent = 0,
  double? iopvPremiumRate,
}) {
  final close = prevClose ?? currentPrice;
  return StockQuote(
    fullSymbol: fullSymbol,
    code: code,
    name: name,
    currentPrice: currentPrice,
    prevClose: close,
    openPrice: close,
    highPrice: currentPrice > close ? currentPrice : close,
    lowPrice: currentPrice < close ? currentPrice : close,
    changePercent: changePercent,
    iopvPremiumRate: iopvPremiumRate,
    updatedAt: DateTime(2026, 12, 18, 10, 30),
  );
}
