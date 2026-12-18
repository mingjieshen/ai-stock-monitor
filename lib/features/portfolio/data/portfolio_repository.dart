import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../../../core/database/app_database.dart';
import '../domain/holding.dart';

/// SQLite-backed persistence for holdings and alert logs.
class PortfolioRepository {
  PortfolioRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Returns all holdings ordered by creation time (oldest first).
  Future<List<Holding>> getAllHoldings() async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.holdingsTable,
      orderBy: 'created_at ASC, full_symbol ASC',
    );
    return rows.map(_holdingFromRow).toList();
  }

  /// Inserts [holding] or replaces the existing row with the same
  /// `full_symbol`.
  Future<void> upsertHolding(Holding holding) async {
    final db = await _appDatabase.database;
    await db.insert(AppDatabase.holdingsTable, <String, Object?>{
      'full_symbol': holding.fullSymbol,
      'code': holding.code,
      'name': holding.name,
      'shares': holding.shares,
      'cost_price': holding.costPrice,
      'created_at': holding.createdAt.millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Deletes the holding identified by [fullSymbol].
  Future<void> deleteHolding(String fullSymbol) async {
    final db = await _appDatabase.database;
    await db.delete(
      AppDatabase.holdingsTable,
      where: 'full_symbol = ?',
      whereArgs: <Object?>[fullSymbol],
    );
  }

  /// Persists an alert log entry for later display/history.
  Future<void> insertAlertLog({
    required String tradingDate,
    required String fullSymbol,
    required String name,
    required String alertType,
    required String message,
    int? tier,
    DateTime? createdAt,
  }) async {
    final db = await _appDatabase.database;
    await db.insert(AppDatabase.alertLogsTable, <String, Object?>{
      'trading_date': tradingDate,
      'full_symbol': fullSymbol,
      'name': name,
      'alert_type': alertType,
      'tier': tier,
      'message': message,
      'created_at': (createdAt ?? DateTime.now()).millisecondsSinceEpoch,
    });
  }

  /// Returns alert logs ordered by newest first.
  Future<List<Map<String, Object?>>> getAlertLogs({int limit = 50}) async {
    if (limit <= 0) {
      return const <Map<String, Object?>>[];
    }
    final db = await _appDatabase.database;
    return db.query(
      AppDatabase.alertLogsTable,
      orderBy: 'created_at DESC, id DESC',
      limit: limit,
    );
  }

  /// Persists an AI diagnosis report for later display in the AI tab.
  Future<void> insertAiReport({
    required String reportDate,
    required String modelUsed,
    required String riskLevel,
    required int riskScore,
    required String content,
    DateTime? generatedAt,
  }) async {
    final db = await _appDatabase.database;
    await db.insert(AppDatabase.aiReportsTable, <String, Object?>{
      'report_date': reportDate,
      'model_used': modelUsed,
      'risk_level': riskLevel,
      'risk_score': riskScore,
      'content': content,
      'generated_at': (generatedAt ?? DateTime.now()).millisecondsSinceEpoch,
    });
  }

  /// Returns AI diagnosis reports ordered by newest first.
  Future<List<Map<String, Object?>>> getAiReports({int limit = 10}) async {
    if (limit <= 0) {
      return const <Map<String, Object?>>[];
    }
    final db = await _appDatabase.database;
    return db.query(
      AppDatabase.aiReportsTable,
      orderBy: 'generated_at DESC, id DESC',
      limit: limit,
    );
  }

  static Holding _holdingFromRow(Map<String, Object?> row) {
    final rawCost = row['cost_price'];
    return Holding(
      fullSymbol: row['full_symbol'] as String,
      code: row['code'] as String,
      name: row['name'] as String,
      shares: (row['shares'] as num).toInt(),
      costPrice: rawCost == null ? null : (rawCost as num).toDouble(),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as num).toInt(),
      ),
    );
  }
}
