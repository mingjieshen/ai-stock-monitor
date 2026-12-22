import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/portfolio_series.dart';

void main() {
  final holdingA = Holding(
    fullSymbol: 'sh600000',
    code: '600000',
    name: '浦发银行',
    shares: 100,
    costPrice: 10,
    createdAt: DateTime(2026, 12, 1),
  );
  final holdingB = Holding(
    fullSymbol: 'sz000001',
    code: '000001',
    name: '平安银行',
    shares: 200,
    createdAt: DateTime(2026, 12, 1),
  );

  KlineBar bar(DateTime date, double close) => KlineBar(
    date: date,
    open: close,
    close: close,
    high: close + 1,
    low: close - 1,
    volume: 1000,
  );

  group('buildPortfolioSeries', () {
    test('combines two holdings with aligned dates', () {
      final klines = <String, List<KlineBar>>{
        'sh600000': [
          bar(DateTime(2026, 12, 1), 10),
          bar(DateTime(2026, 12, 2), 11),
          bar(DateTime(2026, 12, 3), 12),
        ],
        'sz000001': [
          bar(DateTime(2026, 12, 1), 20),
          bar(DateTime(2026, 12, 2), 19),
          bar(DateTime(2026, 12, 3), 21),
        ],
      };
      final series = buildPortfolioSeries(
        holdings: <Holding>[holdingA, holdingB],
        klines: klines,
      );
      expect(series, hasLength(3));
      expect(series[0].value, 10 * 100 + 20 * 200); // 5000
      expect(series[1].value, 11 * 100 + 19 * 200); // 4900
      expect(series[2].value, 12 * 100 + 21 * 200); // 5400
      expect(series.first.date, DateTime(2026, 12, 1));
    });

    test('forward-fills a holding that misses a trading day', () {
      final klines = <String, List<KlineBar>>{
        'sh600000': [
          bar(DateTime(2026, 12, 1), 10),
          bar(DateTime(2026, 12, 3), 12),
        ],
        'sz000001': [
          bar(DateTime(2026, 12, 1), 20),
          bar(DateTime(2026, 12, 2), 19),
          bar(DateTime(2026, 12, 3), 21),
        ],
      };
      final series = buildPortfolioSeries(
        holdings: <Holding>[holdingA, holdingB],
        klines: klines,
      );
      expect(series, hasLength(3));
      // 12-02: A carries forward 10, B drops to 19.
      expect(series[1].value, 10 * 100 + 19 * 200);
    });

    test('excludes days before the first bar and handles empty data', () {
      final klines = <String, List<KlineBar>>{
        'sh600000': [bar(DateTime(2026, 12, 2), 11)],
        'sz000001': [bar(DateTime(2026, 12, 1), 20)],
      };
      final series = buildPortfolioSeries(
        holdings: <Holding>[holdingA, holdingB],
        klines: klines,
      );
      expect(series, hasLength(2));
      // 12-01: only B contributes.
      expect(series[0].value, 20 * 200);
      expect(series[1].value, 11 * 100 + 20 * 200);

      expect(
        buildPortfolioSeries(
          holdings: <Holding>[holdingA],
          klines: const <String, List<KlineBar>>{},
        ),
        isEmpty,
      );
      expect(
        buildPortfolioSeries(
          holdings: const <Holding>[],
          klines: const <String, List<KlineBar>>{},
        ),
        isEmpty,
      );
    });

    test('a holding without klines produces no dates (empty series)', () {
      final series = buildPortfolioSeries(
        holdings: <Holding>[holdingA],
        klines: <String, List<KlineBar>>{
          'sz000001': [bar(DateTime(2026, 12, 1), 20)],
        },
      );
      expect(series, isEmpty);
    });
  });

  group('portfolioChangePct', () {
    test('computes day-over-day change and guards non-positive previous', () {
      expect(portfolioChangePct(110, 100), closeTo(10.0, 1e-9));
      expect(portfolioChangePct(90, 100), closeTo(-10.0, 1e-9));
      expect(portfolioChangePct(100, 0), isNull);
      expect(portfolioChangePct(100, -5), isNull);
    });
  });
}
