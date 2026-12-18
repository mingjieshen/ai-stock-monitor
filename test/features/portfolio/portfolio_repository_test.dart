import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/portfolio/data/portfolio_repository.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late PortfolioRepository repository;

  setUp(() {
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    repository = PortfolioRepository(appDatabase);
  });

  tearDown(() async {
    await appDatabase.close();
  });

  StockQuote sampleQuote({
    double currentPrice = 7.600,
    double prevClose = 7.557,
  }) {
    return StockQuote(
      fullSymbol: 'sh518880',
      code: '518880',
      name: '黄金ETF华安',
      currentPrice: currentPrice,
      prevClose: prevClose,
      openPrice: 7.594,
      highPrice: 7.603,
      lowPrice: 7.591,
      changePercent: 0.57,
      iopvPremiumRate: -0.04,
      updatedAt: DateTime(2026, 12, 18, 9, 42, 16),
    );
  }

  test(
    'upsertHolding inserts a holding and getAllHoldings reads it back',
    () async {
      final createdAt = DateTime(2026, 12, 18, 9, 30, 15);
      final holding = Holding(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        shares: 800,
        costPrice: 7.55,
        createdAt: createdAt,
      );

      await repository.upsertHolding(holding);
      final holdings = await repository.getAllHoldings();

      expect(holdings, hasLength(1));
      final saved = holdings.single;
      expect(saved.fullSymbol, 'sh518880');
      expect(saved.code, '518880');
      expect(saved.name, '黄金ETF华安');
      expect(saved.shares, 800);
      expect(saved.costPrice, 7.55);
      expect(saved.createdAt, createdAt);
    },
  );

  test('costPrice is persisted and read back as null when omitted', () async {
    final holding = Holding(
      fullSymbol: 'sz300454',
      code: '300454',
      name: '深信服',
      shares: 100,
      createdAt: DateTime(2026, 12, 18, 10),
    );

    await repository.upsertHolding(holding);
    final holdings = await repository.getAllHoldings();

    expect(holdings, hasLength(1));
    expect(holdings.single.fullSymbol, 'sz300454');
    expect(holdings.single.costPrice, isNull);
  });

  test(
    'upsertHolding with the same fullSymbol updates the existing row',
    () async {
      await repository.upsertHolding(
        Holding(
          fullSymbol: 'sh518880',
          code: '518880',
          name: '黄金ETF华安',
          shares: 800,
          costPrice: 7.55,
          createdAt: DateTime(2026, 12, 18, 9, 30),
        ),
      );

      await repository.upsertHolding(
        Holding(
          fullSymbol: 'sh518880',
          code: '518880',
          name: '黄金ETF华安',
          shares: 1200,
          costPrice: 7.62,
          createdAt: DateTime(2026, 12, 18, 10, 0),
        ),
      );

      final holdings = await repository.getAllHoldings();
      expect(holdings, hasLength(1));
      expect(holdings.single.shares, 1200);
      expect(holdings.single.costPrice, 7.62);
    },
  );

  test('deleteHolding removes the matching holding', () async {
    await repository.upsertHolding(
      Holding(
        fullSymbol: 'sh518880',
        code: '518880',
        name: '黄金ETF华安',
        shares: 800,
        costPrice: 7.55,
        createdAt: DateTime(2026, 12, 18, 9, 30),
      ),
    );

    await repository.deleteHolding('sh518880');

    expect(await repository.getAllHoldings(), isEmpty);
  });

  test('creates holdings, alert_logs and ai_reports tables', () async {
    final db = await appDatabase.database;
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final tableNames = rows.map((row) => row['name'] as String).toSet();
    expect(
      tableNames,
      containsAll(<String>['holdings', 'alert_logs', 'ai_reports']),
    );
  });

  test('computes market value, today PnL and cumulative PnL', () {
    final holding = Holding(
      fullSymbol: 'sh518880',
      code: '518880',
      name: '黄金ETF华安',
      shares: 800,
      costPrice: 7.55,
      createdAt: DateTime(2026, 12, 18, 9, 30),
    );
    final quote = sampleQuote();

    expect(holding.marketValue(quote), closeTo(7.600 * 800, 1e-9));
    expect(holding.todayPnl(quote), closeTo((7.600 - 7.557) * 800, 1e-9));
    expect(holding.totalPnl(quote), closeTo((7.600 - 7.55) * 800, 1e-9));
    expect(
      holding.totalPnlPct(quote),
      closeTo((7.600 - 7.55) / 7.55 * 100, 1e-9),
    );
  });

  test('returns zero cumulative PnL without NaN when costPrice is null', () {
    final holding = Holding(
      fullSymbol: 'sh518880',
      code: '518880',
      name: '黄金ETF华安',
      shares: 800,
      createdAt: DateTime(2026, 12, 18, 9, 30),
    );
    final quote = sampleQuote();

    expect(holding.totalPnl(quote), 0);
    expect(holding.totalPnlPct(quote), 0);
    expect(holding.totalPnlPct(quote).isNaN, isFalse);
    expect(holding.totalPnlPct(quote).isInfinite, isFalse);
  });

  test('returns zero cumulative PnL for non-positive costPrice', () {
    final zeroCost = Holding(
      fullSymbol: 'sh518880',
      code: '518880',
      name: '黄金ETF华安',
      shares: 800,
      costPrice: 0,
      createdAt: DateTime(2026, 12, 18, 9, 30),
    );
    final negativeCost = Holding(
      fullSymbol: 'sh518880',
      code: '518880',
      name: '黄金ETF华安',
      shares: 800,
      costPrice: -1,
      createdAt: DateTime(2026, 12, 18, 9, 30),
    );
    final quote = sampleQuote();

    for (final holding in <Holding>[zeroCost, negativeCost]) {
      expect(holding.totalPnl(quote), 0);
      expect(holding.totalPnlPct(quote), 0);
    }
  });

  test(
    'insertAlertLog stores alerts and getAlertLogs reads them back',
    () async {
      final firstCreatedAt = DateTime(2026, 12, 18, 9, 45);
      final secondCreatedAt = DateTime(2026, 12, 18, 9, 50);

      await repository.insertAlertLog(
        tradingDate: '2026-12-18',
        fullSymbol: 'sh518880',
        name: '黄金ETF华安',
        alertType: 'price_up',
        tier: 2,
        message: '现价 7.600 创日内新高',
        createdAt: firstCreatedAt,
      );
      await repository.insertAlertLog(
        tradingDate: '2026-12-18',
        fullSymbol: 'sz300454',
        name: '深信服',
        alertType: 'volume_spike',
        tier: 1,
        message: '成交量明显放大',
        createdAt: secondCreatedAt,
      );

      final logs = await repository.getAlertLogs();
      expect(logs, hasLength(2));
      expect(logs.first['id'], isA<int>());
      expect(logs.first['trading_date'], '2026-12-18');
      expect(logs.first['full_symbol'], 'sz300454');
      expect(logs.first['name'], '深信服');
      expect(logs.first['alert_type'], 'volume_spike');
      expect(logs.first['tier'], 1);
      expect(logs.first['message'], '成交量明显放大');
      expect(logs.first['created_at'], secondCreatedAt.millisecondsSinceEpoch);
      expect(logs.last['full_symbol'], 'sh518880');
      expect(logs.last['alert_type'], 'price_up');

      final limited = await repository.getAlertLogs(limit: 1);
      expect(limited, hasLength(1));
      expect(limited.single['full_symbol'], 'sz300454');
    },
  );
}
