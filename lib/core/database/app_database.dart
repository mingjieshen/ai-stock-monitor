import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Lazily-initialized SQLite database shared by the whole app.
///
/// The schema is created up front with all tables required by the app
/// (`holdings`, `alert_logs`, `ai_reports`) so later features can use them
/// without a schema migration.
///
/// Tests can inject a [DatabaseFactory] (for example `databaseFactoryFfi`)
/// and a [path] (for example `inMemoryDatabasePath`). In production the
/// default sqflite factory and `<databasesPath>/ai_stock_monitor.db` are used.
class AppDatabase {
  AppDatabase({this.factory, this.path});

  static const int schemaVersion = 1;
  static const String defaultDatabaseName = 'ai_stock_monitor.db';

  static const String holdingsTable = 'holdings';
  static const String alertLogsTable = 'alert_logs';
  static const String aiReportsTable = 'ai_reports';

  /// Injected database factory; defaults to sqflite's global factory.
  final DatabaseFactory? factory;

  /// Injected database path; defaults to `<databasesPath>/ai_stock_monitor.db`.
  final String? path;

  Future<Database>? _openFuture;

  /// Opens the database on first access and reuses the same instance
  /// afterwards.
  Future<Database> get database => _openFuture ??= _open();

  Future<Database> _open() async {
    final resolvedFactory = factory ?? databaseFactory;
    final resolvedPath =
        path ??
        p.join(await resolvedFactory.getDatabasesPath(), defaultDatabaseName);
    return resolvedFactory.openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(version: schemaVersion, onCreate: _onCreate),
    );
  }

  static Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $holdingsTable (
        full_symbol TEXT PRIMARY KEY,
        code TEXT NOT NULL,
        name TEXT NOT NULL,
        shares INTEGER NOT NULL,
        cost_price REAL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $alertLogsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        trading_date TEXT,
        full_symbol TEXT,
        name TEXT,
        alert_type TEXT,
        tier INTEGER,
        message TEXT,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $aiReportsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        report_date TEXT,
        model_used TEXT,
        risk_level TEXT,
        risk_score INTEGER,
        content TEXT,
        generated_at INTEGER NOT NULL
      )
    ''');
  }

  /// Closes the database if it has been opened.
  Future<void> close() async {
    final future = _openFuture;
    _openFuture = null;
    if (future == null) {
      return;
    }
    try {
      final db = await future;
      await db.close();
    } catch (_) {
      // Opening failed; nothing to close.
    }
  }
}
