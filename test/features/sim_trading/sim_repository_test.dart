import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/sim_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/domain/sim_engine.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late SimRepository repository;

  setUp(() {
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    repository = SimRepository(appDatabase);
  });

  tearDown(() async {
    await appDatabase.close();
  });

  SimPosition position({
    int quantity = 500,
    int sellableQty = 0,
    double avgCost = 1500,
    String lastBuyDate = '2026-12-18',
  }) {
    return SimPosition(
      fullSymbol: 'sh600519',
      name: '贵州茅台',
      quantity: quantity,
      sellableQty: sellableQty,
      avgCost: avgCost,
      lastBuyDate: lastBuyDate,
    );
  }

  SimTrade trade({bool isBuy = true, int quantity = 100}) {
    return SimTrade(
      fullSymbol: 'sh600519',
      name: '贵州茅台',
      isBuy: isBuy,
      price: 1510,
      quantity: quantity,
      amount: 151000,
      fee: 37.75,
      tradedAt: DateTime(2026, 12, 18, 10, 30),
    );
  }

  test('getOrCreateAccount creates a 100万 account exactly once', () async {
    final first = await repository.getOrCreateAccount();
    expect(first.cash, SimEngine.defaultInitialCash);
    expect(first.initialCash, SimEngine.defaultInitialCash);

    final second = await repository.getOrCreateAccount();
    expect(
      second.createdAt.millisecondsSinceEpoch,
      first.createdAt.millisecondsSinceEpoch,
    );
  });

  test('executeBuy updates cash, position and trade log atomically', () async {
    await repository.getOrCreateAccount();
    final result = SimEngine.tryBuy(cash: 1000000, price: 1510, quantity: 100);
    final newPosition = position(quantity: 0).afterBuy(
      addedQty: 100,
      amount: result.amount,
      fee: result.fee,
      today: '2026-12-18',
    );
    await repository.executeBuy(
      newCash: result.cashAfter,
      position: newPosition,
      trade: trade(),
    );

    final account = await repository.getOrCreateAccount();
    expect(account.cash, closeTo(result.cashAfter, 1e-9));

    final positions = await repository.getPositions();
    expect(positions.single.quantity, 100);
    expect(positions.single.sellableQty, 0);

    final trades = await repository.getTrades();
    expect(trades.single.isBuy, isTrue);
    expect(trades.single.quantity, 100);
  });

  test('executeSell closes a position and deletes the row', () async {
    await repository.getOrCreateAccount();
    await repository.upsertPosition(position(quantity: 200, sellableQty: 200));
    await repository.executeSell(
      newCash: 1000000 + 200 * 1510 - 100,
      position: null,
      trade: trade(isBuy: false, quantity: 200),
    );
    expect(await repository.getPositions(), isEmpty);
    expect((await repository.getTrades()).single.isBuy, isFalse);
  });

  test('executeSell partially closes and keeps the remainder', () async {
    await repository.getOrCreateAccount();
    final before = position(quantity: 500, sellableQty: 500);
    await repository.upsertPosition(before);
    final remaining = before.afterSell(200)!;
    await repository.executeSell(
      newCash: 1000000 + 200 * 1510 - 100,
      position: remaining,
      trade: trade(isBuy: false, quantity: 200),
    );
    final positions = await repository.getPositions();
    expect(positions.single.quantity, 300);
    expect(positions.single.sellableQty, 300);
  });

  test('snapshots replace by date and read back in order', () async {
    await repository.upsertSnapshot(
      const SimSnapshot(
        date: '2026-12-17',
        totalAsset: 1000000,
        cash: 1000000,
        positionValue: 0,
      ),
    );
    await repository.upsertSnapshot(
      const SimSnapshot(
        date: '2026-12-18',
        totalAsset: 1010000,
        cash: 900000,
        positionValue: 110000,
      ),
    );
    // Same date replaces the previous value.
    await repository.upsertSnapshot(
      const SimSnapshot(
        date: '2026-12-18',
        totalAsset: 1020000,
        cash: 900000,
        positionValue: 120000,
      ),
    );
    final snapshots = await repository.getSnapshots();
    expect(snapshots.length, 2);
    expect(snapshots.last.totalAsset, 1020000);
  });

  test('resetAccount clears trades, positions, snapshots and cash', () async {
    await repository.getOrCreateAccount();
    await repository.upsertPosition(position());
    await repository.executeBuy(
      newCash: 900000,
      position: position(quantity: 100),
      trade: trade(),
    );
    await repository.upsertSnapshot(
      const SimSnapshot(
        date: '2026-12-18',
        totalAsset: 1000000,
        cash: 900000,
        positionValue: 100000,
      ),
    );

    final fresh = await repository.resetAccount();
    expect(fresh.cash, SimEngine.defaultInitialCash);
    expect(await repository.getPositions(), isEmpty);
    expect(await repository.getTrades(), isEmpty);
    expect(await repository.getSnapshots(), isEmpty);
  });
}
