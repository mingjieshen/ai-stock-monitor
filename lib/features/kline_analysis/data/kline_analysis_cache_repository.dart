import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../../../core/database/app_database.dart';

/// Persists the latest AI plain-language K-line analysis per stock so it does
/// not have to be regenerated every time the sheet opens. One row per symbol;
/// regenerating overwrites it.
class KlineAnalysisCacheRepository {
  KlineAnalysisCacheRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  Future<void> upsert({
    required String fullSymbol,
    required String name,
    required String content,
    String? modelUsed,
    DateTime? generatedAt,
  }) async {
    final db = await _appDatabase.database;
    await db.insert(
      AppDatabase.klineAnalysisCacheTable,
      <String, Object?>{
        'full_symbol': fullSymbol,
        'name': name,
        'content': content,
        'model_used': modelUsed,
        'generated_at': (generatedAt ?? DateTime.now()).millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns the cached analysis row for [fullSymbol], or `null`.
  Future<Map<String, Object?>?> get(String fullSymbol) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.klineAnalysisCacheTable,
      where: 'full_symbol = ?',
      whereArgs: <Object?>[fullSymbol],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return rows.first;
  }
}
