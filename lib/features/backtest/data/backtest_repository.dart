import '../../../core/database/app_database.dart';

/// SQLite-backed persistence for strategy backtest history (one row per run).
class BacktestRepository {
  BacktestRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Inserts a completed backtest run for later viewing.
  Future<int> insertBacktestReport({
    required String fullSymbol,
    required String name,
    required String strategyText,
    required String strategyJson,
    required String resultJson,
    String? modelUsed,
    DateTime? generatedAt,
  }) async {
    final db = await _appDatabase.database;
    return db.insert(AppDatabase.backtestReportsTable, <String, Object?>{
      'full_symbol': fullSymbol,
      'name': name,
      'strategy_text': strategyText,
      'strategy_json': strategyJson,
      'result_json': resultJson,
      'model_used': modelUsed,
      'generated_at': (generatedAt ?? DateTime.now()).millisecondsSinceEpoch,
    });
  }

  /// Returns stored backtest reports for [fullSymbol], newest first.
  Future<List<Map<String, Object?>>> getBacktestReports(
    String fullSymbol, {
    int limit = 20,
  }) async {
    if (limit <= 0) {
      return const <Map<String, Object?>>[];
    }
    final db = await _appDatabase.database;
    return db.query(
      AppDatabase.backtestReportsTable,
      where: 'full_symbol = ?',
      whereArgs: <Object?>[fullSymbol],
      orderBy: 'generated_at DESC, id DESC',
      limit: limit,
    );
  }

  /// Deletes one stored report by id.
  Future<void> deleteBacktestReport(int id) async {
    final db = await _appDatabase.database;
    await db.delete(
      AppDatabase.backtestReportsTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }
}
