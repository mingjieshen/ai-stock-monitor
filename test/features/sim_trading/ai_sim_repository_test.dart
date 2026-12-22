import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/ai_sim_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/domain/ai_sim_engine.dart';
import 'package:ai_stock_monitor/features/sim_trading/domain/sim_engine.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late AiSimRepository repository;

  setUp(() {
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    repository = AiSimRepository(appDatabase);
  });

  tearDown(() async {
    await appDatabase.close();
  });

  SimPosition position({
    int quantity = 500,
    int sellableQty = 0,
    double avgCost = 40,
    String lastBuyDate = '2026-12-22',
  }) {
    return SimPosition(
      fullSymbol: 'sh600036',
      name: '招商银行',
      quantity: quantity,
      sellableQty: sellableQty,
      avgCost: avgCost,
      lastBuyDate: lastBuyDate,
    );
  }

  AiSimTrade trade({bool isBuy = true, int quantity = 100}) {
    return AiSimTrade(
      fullSymbol: 'sh600036',
      name: '招商银行',
      isBuy: isBuy,
      price: 40,
      quantity: quantity,
      amount: 40.0 * quantity,
      fee: 5,
      reason: '放量突破',
      tradedAt: DateTime(2026, 12, 22, 10, 30),
    );
  }

  test('getOrCreateAccount creates a 10万 account once with an initial '
      'equity point', () async {
    final created = DateTime(2026, 12, 22, 9, 30);
    final first = await repository.getOrCreateAccount(now: created);
    expect(first.cash, AiSimEngine.initialCash);
    expect(first.initialCash, 100000);
    expect(first.lastDecisionAt, isNull);

    final second = await repository.getOrCreateAccount();
    expect(
      second.createdAt.millisecondsSinceEpoch,
      first.createdAt.millisecondsSinceEpoch,
    );

    final points = await repository.getEquityPoints();
    expect(points.length, 1);
    expect(points.single.totalAsset, 100000);
    expect(points.single.cash, 100000);
    expect(points.single.positionValue, 0);
    expect(points.single.recordedAt, created);
  });

  test('executeBuy updates cash, position and trade log with reason', () async {
    await repository.getOrCreateAccount();
    final result = SimEngine.tryBuy(cash: 100000, price: 40, quantity: 500);
    final newPosition = position(quantity: 0).afterBuy(
      addedQty: 500,
      amount: result.amount,
      fee: result.fee,
      today: '2026-12-22',
    );
    await repository.executeBuy(
      newCash: result.cashAfter,
      position: newPosition,
      trade: trade(quantity: 500),
    );

    final account = await repository.getOrCreateAccount();
    expect(account.cash, closeTo(result.cashAfter, 1e-9));

    final positions = await repository.getPositions();
    expect(positions.single.quantity, 500);
    expect(positions.single.sellableQty, 0);

    final trades = await repository.getTrades();
    expect(trades.single.isBuy, isTrue);
    expect(trades.single.quantity, 500);
    expect(trades.single.reason, '放量突破');
  });

  test('executeSell closes a position and deletes the row', () async {
    await repository.getOrCreateAccount();
    await repository.upsertPosition(position(quantity: 200, sellableQty: 200));
    await repository.executeSell(
      newCash: 100000 + 200 * 40 - 9,
      position: null,
      trade: trade(isBuy: false, quantity: 200),
    );
    expect(await repository.getPositions(), isEmpty);
    expect((await repository.getTrades()).single.isBuy, isFalse);
  });

  test('markDecision and setLastError round-trip', () async {
    await repository.getOrCreateAccount();
    final decidedAt = DateTime(2026, 12, 22, 10, 5);
    await repository.markDecision(
      decisionAt: decidedAt,
      summary: '银行护盘，小仓位试多',
      model: 'deepseek-chat',
    );
    var account = await repository.getOrCreateAccount();
    expect(account.lastDecisionAt, decidedAt);
    expect(account.lastSummary, '银行护盘，小仓位试多');
    expect(account.lastModel, 'deepseek-chat');
    expect(account.lastError, isNull);

    await repository.setLastError('AI 请求失败：HTTP 401');
    account = await repository.getOrCreateAccount();
    expect(account.lastError, 'AI 请求失败：HTTP 401');
    // The last successful decision timestamp is preserved.
    expect(account.lastDecisionAt, decidedAt);
    expect(account.lastSummary, '银行护盘，小仓位试多');

    // The next successful decision clears the error.
    await repository.markDecision(
      decisionAt: decidedAt.add(const Duration(minutes: 5)),
      summary: '继续观望',
      model: 'deepseek-chat',
    );
    account = await repository.getOrCreateAccount();
    expect(account.lastError, isNull);
    expect(account.lastSummary, '继续观望');
  });

  test('equity points are returned chronologically and limited to newest',
      () async {
    final base = DateTime(2026, 12, 22, 9, 30);
    for (var i = 0; i < 5; i++) {
      await repository.addEquityPoint(
        AiSimEquityPoint(
          recordedAt: base.add(Duration(minutes: 5 * i)),
          totalAsset: 100000 + i * 10,
          cash: 100000,
          positionValue: i * 10.0,
        ),
      );
    }
    final all = await repository.getEquityPoints();
    expect(all.length, 5);
    expect(all.first.totalAsset, 100000);
    expect(all.last.totalAsset, 100040);

    final newest = await repository.getEquityPoints(limit: 2);
    expect(newest.length, 2);
    expect(newest.first.totalAsset, 100030);
    expect(newest.last.totalAsset, 100040);
  });

  test('resetAccount clears positions, trades, equity and metadata',
      () async {
    final createdAt = DateTime(2026, 12, 22, 9, 30);
    await repository.getOrCreateAccount(now: createdAt);
    await repository.upsertPosition(position(sellableQty: 100));
    await repository.executeBuy(
      newCash: 96000,
      position: position(quantity: 100),
      trade: trade(),
    );
    await repository.addEquityPoint(
      AiSimEquityPoint(
        recordedAt: createdAt.add(const Duration(minutes: 5)),
        totalAsset: 99995,
        cash: 96000,
        positionValue: 3995,
      ),
    );
    await repository.markDecision(
      decisionAt: createdAt,
      summary: 'x',
      model: 'm',
    );

    final resetAt = DateTime(2026, 12, 22, 11, 0);
    final fresh = await repository.resetAccount(now: resetAt);
    expect(fresh.cash, 100000);
    expect(fresh.lastDecisionAt, isNull);
    expect(fresh.lastSummary, isNull);
    expect(await repository.getPositions(), isEmpty);
    expect(await repository.getTrades(), isEmpty);
    final points = await repository.getEquityPoints();
    expect(points.length, 1);
    expect(points.single.totalAsset, 100000);
    expect(points.single.recordedAt, resetAt);
  });
}
