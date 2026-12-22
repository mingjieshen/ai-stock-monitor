import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../../../core/database/app_database.dart';
import '../domain/ai_sim_engine.dart';
import '../domain/sim_engine.dart';

/// SQLite-backed persistence for the AI-managed paper-trading account.
///
/// Uses its own tables (`ai_sim_*`), completely separate from the manual
/// paper-trading account in [SimRepository].
class AiSimRepository {
  AiSimRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Returns the singleton account, creating it with ¥100,000 of virtual cash
  /// (and the first equity point) on first access.
  Future<AiSimAccount> getOrCreateAccount({
    double initialCash = AiSimEngine.initialCash,
    DateTime? now,
  }) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.aiSimAccountTable,
      where: 'id = ?',
      whereArgs: <Object?>[1],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return _accountFromRow(rows.first);
    }
    final createdAt = now ?? DateTime.now();
    await db.transaction((txn) async {
      final existing = await txn.query(
        AppDatabase.aiSimAccountTable,
        where: 'id = ?',
        whereArgs: <Object?>[1],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        return;
      }
      await txn.insert(AppDatabase.aiSimAccountTable, <String, Object?>{
        'id': 1,
        'initial_cash': initialCash,
        'cash': initialCash,
        'created_at': createdAt.millisecondsSinceEpoch,
      });
      await txn.insert(AppDatabase.aiSimEquityTable, <String, Object?>{
        'recorded_at': createdAt.millisecondsSinceEpoch,
        'total_asset': initialCash,
        'cash': initialCash,
        'position_value': 0.0,
      });
    });
    return getOrCreateAccount(initialCash: initialCash, now: createdAt);
  }

  /// Returns all AI positions (no day-rollover applied; call
  /// [SimEngine.refreshSellable] before trading or displaying).
  Future<List<SimPosition>> getPositions() async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.aiSimPositionsTable,
      orderBy: 'full_symbol ASC',
    );
    return rows.map(_positionFromRow).toList();
  }

  /// Inserts or replaces one position.
  Future<void> upsertPosition(SimPosition position) async {
    final db = await _appDatabase.database;
    await db.insert(
      AppDatabase.aiSimPositionsTable,
      _positionRow(position),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Executes a buy atomically: cash update + position upsert + trade log.
  Future<void> executeBuy({
    required double newCash,
    required SimPosition position,
    required AiSimTrade trade,
  }) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.update(
        AppDatabase.aiSimAccountTable,
        <String, Object?>{'cash': newCash},
        where: 'id = ?',
        whereArgs: <Object?>[1],
      );
      await txn.insert(
        AppDatabase.aiSimPositionsTable,
        _positionRow(position),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.insert(AppDatabase.aiSimTradesTable, _tradeRow(trade));
    });
  }

  /// Executes a sell atomically: cash update + position upsert/delete + trade
  /// log. [position] is `null` when the position is fully closed.
  Future<void> executeSell({
    required double newCash,
    required SimPosition? position,
    required AiSimTrade trade,
  }) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.update(
        AppDatabase.aiSimAccountTable,
        <String, Object?>{'cash': newCash},
        where: 'id = ?',
        whereArgs: <Object?>[1],
      );
      if (position == null) {
        await txn.delete(
          AppDatabase.aiSimPositionsTable,
          where: 'full_symbol = ?',
          whereArgs: <Object?>[trade.fullSymbol],
        );
      } else {
        await txn.insert(
          AppDatabase.aiSimPositionsTable,
          _positionRow(position),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await txn.insert(AppDatabase.aiSimTradesTable, _tradeRow(trade));
    });
  }

  /// Returns executed AI trades, newest first.
  Future<List<AiSimTrade>> getTrades({int limit = 100}) async {
    if (limit <= 0) {
      return const <AiSimTrade>[];
    }
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.aiSimTradesTable,
      orderBy: 'traded_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(_tradeFromRow).toList();
  }

  /// Appends one equity point to the P&L curve.
  Future<void> addEquityPoint(AiSimEquityPoint point) async {
    final db = await _appDatabase.database;
    await db.insert(AppDatabase.aiSimEquityTable, <String, Object?>{
      'recorded_at': point.recordedAt.millisecondsSinceEpoch,
      'total_asset': point.totalAsset,
      'cash': point.cash,
      'position_value': point.positionValue,
    });
  }

  /// Returns the newest [limit] equity points in chronological order.
  Future<List<AiSimEquityPoint>> getEquityPoints({int limit = 600}) async {
    if (limit <= 0) {
      return const <AiSimEquityPoint>[];
    }
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.aiSimEquityTable,
      orderBy: 'recorded_at DESC, id DESC',
      limit: limit,
    );
    return rows.reversed.map(_equityFromRow).toList();
  }

  /// Records a successful AI decision: timestamp, market view, model name and
  /// clears the previous error.
  Future<void> markDecision({
    required DateTime decisionAt,
    required String summary,
    required String model,
  }) async {
    final db = await _appDatabase.database;
    await db.update(
      AppDatabase.aiSimAccountTable,
      <String, Object?>{
        'last_decision_at': decisionAt.millisecondsSinceEpoch,
        'last_summary': summary,
        'last_model': model,
        'last_error': null,
      },
      where: 'id = ?',
      whereArgs: <Object?>[1],
    );
  }

  /// Records the latest AI failure without touching the last successful
  /// decision timestamp. Passing `null` clears the error.
  Future<void> setLastError(String? error) async {
    final db = await _appDatabase.database;
    await db.update(
      AppDatabase.aiSimAccountTable,
      <String, Object?>{'last_error': error},
      where: 'id = ?',
      whereArgs: <Object?>[1],
    );
  }

  /// Clears the AI account (positions, trades, equity curve) and starts a
  /// fresh ¥100,000 account.
  Future<AiSimAccount> resetAccount({
    double initialCash = AiSimEngine.initialCash,
    DateTime? now,
  }) async {
    final db = await _appDatabase.database;
    await db.transaction((txn) async {
      await txn.delete(AppDatabase.aiSimTradesTable);
      await txn.delete(AppDatabase.aiSimPositionsTable);
      await txn.delete(AppDatabase.aiSimEquityTable);
      await txn.delete(AppDatabase.aiSimAccountTable);
    });
    return getOrCreateAccount(initialCash: initialCash, now: now);
  }

  static Map<String, Object?> _positionRow(SimPosition position) =>
      <String, Object?>{
        'full_symbol': position.fullSymbol,
        'name': position.name,
        'quantity': position.quantity,
        'sellable_qty': position.sellableQty,
        'avg_cost': position.avgCost,
        'last_buy_date': position.lastBuyDate,
      };

  static Map<String, Object?> _tradeRow(AiSimTrade trade) => <String, Object?>{
    'full_symbol': trade.fullSymbol,
    'name': trade.name,
    'side': trade.isBuy ? 'buy' : 'sell',
    'price': trade.price,
    'quantity': trade.quantity,
    'amount': trade.amount,
    'fee': trade.fee,
    'reason': trade.reason,
    'traded_at': trade.tradedAt.millisecondsSinceEpoch,
  };

  static AiSimAccount _accountFromRow(Map<String, Object?> row) {
    final lastDecisionAt = row['last_decision_at'];
    return AiSimAccount(
      initialCash: (row['initial_cash'] as num).toDouble(),
      cash: (row['cash'] as num).toDouble(),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as num).toInt(),
      ),
      lastDecisionAt: lastDecisionAt is num
          ? DateTime.fromMillisecondsSinceEpoch(lastDecisionAt.toInt())
          : null,
      lastSummary: row['last_summary'] as String?,
      lastModel: row['last_model'] as String?,
      lastError: row['last_error'] as String?,
    );
  }

  static SimPosition _positionFromRow(Map<String, Object?> row) =>
      SimPosition(
        fullSymbol: row['full_symbol'] as String,
        name: row['name'] as String,
        quantity: (row['quantity'] as num).toInt(),
        sellableQty: (row['sellable_qty'] as num).toInt(),
        avgCost: (row['avg_cost'] as num).toDouble(),
        lastBuyDate: row['last_buy_date'] as String,
      );

  static AiSimTrade _tradeFromRow(Map<String, Object?> row) => AiSimTrade(
    id: (row['id'] as num).toInt(),
    fullSymbol: row['full_symbol'] as String,
    name: row['name'] as String,
    isBuy: row['side'] == 'buy',
    price: (row['price'] as num).toDouble(),
    quantity: (row['quantity'] as num).toInt(),
    amount: (row['amount'] as num).toDouble(),
    fee: (row['fee'] as num).toDouble(),
    reason: (row['reason'] as String?) ?? '',
    tradedAt: DateTime.fromMillisecondsSinceEpoch(
      (row['traded_at'] as num).toInt(),
    ),
  );

  static AiSimEquityPoint _equityFromRow(Map<String, Object?> row) =>
      AiSimEquityPoint(
        recordedAt: DateTime.fromMillisecondsSinceEpoch(
          (row['recorded_at'] as num).toInt(),
        ),
        totalAsset: (row['total_asset'] as num).toDouble(),
        cash: (row['cash'] as num).toDouble(),
        positionValue: (row['position_value'] as num).toDouble(),
      );
}
