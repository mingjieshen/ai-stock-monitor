import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../../../core/database/app_database.dart';
import '../domain/sim_engine.dart';

/// SQLite-backed persistence for the paper-trading account.
class SimRepository {
  SimRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Returns the singleton account, creating it with [initialCash] on first
  /// access.
  Future<SimAccount> getOrCreateAccount({
    double initialCash = SimEngine.defaultInitialCash,
  }) async {
    final db = await _appDatabase.database;
    final rows = await db.query(AppDatabase.simAccountTable, limit: 1);
    if (rows.isNotEmpty) {
      return SimAccount(
        initialCash: (rows.first['initial_cash'] as num).toDouble(),
        cash: (rows.first['cash'] as num).toDouble(),
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (rows.first['created_at'] as num).toInt(),
        ),
      );
    }
    final createdAt = DateTime.now();
    await db.insert(AppDatabase.simAccountTable, <String, Object?>{
      'id': 1,
      'initial_cash': initialCash,
      'cash': initialCash,
      'created_at': createdAt.millisecondsSinceEpoch,
    });
    return SimAccount(
      initialCash: initialCash,
      cash: initialCash,
      createdAt: createdAt,
    );
  }

  /// Updates the account's cash balance.
  Future<void> updateCash(double cash) async {
    final db = await _appDatabase.database;
    await db.update(
      AppDatabase.simAccountTable,
      <String, Object?>{'cash': cash},
      where: 'id = ?',
      whereArgs: <Object?>[1],
    );
  }

  /// Returns all positions (no day-rollover applied; call
  /// [SimEngine.refreshSellable] before displaying).
  Future<List<SimPosition>> getPositions() async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.simPositionsTable,
      orderBy: 'full_symbol ASC',
    );
    return rows.map(_positionFromRow).toList();
  }

  /// Inserts or replaces one position.
  Future<void> upsertPosition(SimPosition position) async {
    final db = await _appDatabase.database;
    await db.insert(
      AppDatabase.simPositionsTable,
      <String, Object?>{
        'full_symbol': position.fullSymbol,
        'name': position.name,
        'quantity': position.quantity,
        'sellable_qty': position.sellableQty,
        'avg_cost': position.avgCost,
        'last_buy_date': position.lastBuyDate,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Deletes a fully closed position.
  Future<void> deletePosition(String fullSymbol) async {
    final db = await _appDatabase.database;
    await db.delete(
      AppDatabase.simPositionsTable,
      where: 'full_symbol = ?',
      whereArgs: <Object?>[fullSymbol],
    );
  }

  /// Executes a buy atomically: cash update + position upsert + trade log.
  Future<void> executeBuy({
    required double newCash,
    required SimPosition position,
    required SimTrade trade,
  }) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.update(
        AppDatabase.simAccountTable,
        <String, Object?>{'cash': newCash},
        where: 'id = ?',
        whereArgs: <Object?>[1],
      );
      await txn.insert(
        AppDatabase.simPositionsTable,
        <String, Object?>{
          'full_symbol': position.fullSymbol,
          'name': position.name,
          'quantity': position.quantity,
          'sellable_qty': position.sellableQty,
          'avg_cost': position.avgCost,
          'last_buy_date': position.lastBuyDate,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.insert(AppDatabase.simTradesTable, _tradeRow(trade));
    });
  }

  /// Executes a sell atomically: cash update + position upsert/delete + trade
  /// log.
  Future<void> executeSell({
    required double newCash,
    required SimPosition? position,
    required SimTrade trade,
  }) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.update(
        AppDatabase.simAccountTable,
        <String, Object?>{'cash': newCash},
        where: 'id = ?',
        whereArgs: <Object?>[1],
      );
      if (position == null) {
        await txn.delete(
          AppDatabase.simPositionsTable,
          where: 'full_symbol = ?',
          whereArgs: <Object?>[trade.fullSymbol],
        );
      } else {
        await txn.insert(
          AppDatabase.simPositionsTable,
          <String, Object?>{
            'full_symbol': position.fullSymbol,
            'name': position.name,
            'quantity': position.quantity,
            'sellable_qty': position.sellableQty,
            'avg_cost': position.avgCost,
            'last_buy_date': position.lastBuyDate,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await txn.insert(AppDatabase.simTradesTable, _tradeRow(trade));
    });
  }

  /// Returns executed trades, newest first.
  Future<List<SimTrade>> getTrades({int limit = 50}) async {
    if (limit <= 0) {
      return const <SimTrade>[];
    }
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.simTradesTable,
      orderBy: 'traded_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(_tradeFromRow).toList();
  }

  /// Upserts today's equity snapshot.
  Future<void> upsertSnapshot(SimSnapshot snapshot) async {
    final db = await _appDatabase.database;
    await db.insert(
      AppDatabase.simEquityDailyTable,
      <String, Object?>{
        'date': snapshot.date,
        'total_asset': snapshot.totalAsset,
        'cash': snapshot.cash,
        'position_value': snapshot.positionValue,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns equity snapshots ordered by date ascending.
  Future<List<SimSnapshot>> getSnapshots() async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.simEquityDailyTable,
      orderBy: 'date ASC',
    );
    return rows.map(_snapshotFromRow).toList();
  }

  /// Clears everything and recreates a fresh account with [initialCash].
  Future<SimAccount> resetAccount({
    double initialCash = SimEngine.defaultInitialCash,
  }) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.delete(AppDatabase.simTradesTable);
      await txn.delete(AppDatabase.simPositionsTable);
      await txn.delete(AppDatabase.simEquityDailyTable);
      await txn.delete(AppDatabase.simAccountTable);
    });
    return getOrCreateAccount(initialCash: initialCash);
  }

  static Map<String, Object?> _tradeRow(SimTrade trade) =>
      <String, Object?>{
        'full_symbol': trade.fullSymbol,
        'name': trade.name,
        'side': trade.isBuy ? 'buy' : 'sell',
        'price': trade.price,
        'quantity': trade.quantity,
        'amount': trade.amount,
        'fee': trade.fee,
        'traded_at': trade.tradedAt.millisecondsSinceEpoch,
      };

  static SimPosition _positionFromRow(Map<String, Object?> row) => SimPosition(
    fullSymbol: row['full_symbol'] as String,
    name: row['name'] as String,
    quantity: (row['quantity'] as num).toInt(),
    sellableQty: (row['sellable_qty'] as num).toInt(),
    avgCost: (row['avg_cost'] as num).toDouble(),
    lastBuyDate: row['last_buy_date'] as String,
  );

  static SimTrade _tradeFromRow(Map<String, Object?> row) => SimTrade(
    id: (row['id'] as num).toInt(),
    fullSymbol: row['full_symbol'] as String,
    name: row['name'] as String,
    isBuy: row['side'] == 'buy',
    price: (row['price'] as num).toDouble(),
    quantity: (row['quantity'] as num).toInt(),
    amount: (row['amount'] as num).toDouble(),
    fee: (row['fee'] as num).toDouble(),
    tradedAt: DateTime.fromMillisecondsSinceEpoch(
      (row['traded_at'] as num).toInt(),
    ),
  );

  static SimSnapshot _snapshotFromRow(Map<String, Object?> row) => SimSnapshot(
    date: row['date'] as String,
    totalAsset: (row['total_asset'] as num).toDouble(),
    cash: (row['cash'] as num).toDouble(),
    positionValue: (row['position_value'] as num).toDouble(),
  );
}
