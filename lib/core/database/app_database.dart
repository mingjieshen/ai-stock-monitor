import 'dart:async';

import 'package:flutter/foundation.dart';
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

  static const int schemaVersion = 8;
  static const String defaultDatabaseName = 'ai_stock_monitor.db';

  static const String holdingsTable = 'holdings';
  static const String alertLogsTable = 'alert_logs';
  static const String aiReportsTable = 'ai_reports';
  static const String analysisSkillsTable = 'analysis_skills';
  static const String stockAnalysisReportsTable = 'stock_analysis_reports';
  static const String backtestReportsTable = 'backtest_reports';
  static const String simAccountTable = 'sim_account';
  static const String simPositionsTable = 'sim_positions';
  static const String simTradesTable = 'sim_trades';
  static const String simEquityDailyTable = 'sim_equity_daily';
  static const String klineAnalysisCacheTable = 'kline_analysis_cache';
  static const String monitorStateTable = 'monitor_state';
  static const String aiSimAccountTable = 'ai_sim_account';
  static const String aiSimPositionsTable = 'ai_sim_positions';
  static const String aiSimTradesTable = 'ai_sim_trades';
  static const String aiSimEquityTable = 'ai_sim_equity';

  /// Injected database factory; defaults to sqflite's global factory.
  final DatabaseFactory? factory;

  /// Injected database path; defaults to `<databasesPath>/ai_stock_monitor.db`.
  final String? path;

  /// When true, every open in this isolate asks sqflite for a private native
  /// connection (`singleInstance: false`) instead of joining the process-wide
  /// single-instance registry.
  ///
  /// sqflite's single-instance map is static on Android and shared by every
  /// Flutter engine in the app process. Opening the same path from both the
  /// UI engine and the foreground-service engine hands out the *same* native
  /// database id, so closing it (or cleaning up a failed open) in one
  /// isolate breaks the other with `DatabaseException(database_closed)` —
  /// which is exactly what froze the monitor's background cycles and its
  /// notification countdown. The background isolate sets this flag before
  /// touching the database; the UI isolate keeps the default.
  static bool usePrivateConnection = false;

  Future<Database>? _openFuture;

  /// Error markers that indicate the database file itself is unusable
  /// (corrupt header, half-written file, version downgrade, schema errors
  /// from a broken upgrade). Only those are recreated; transient errors such
  /// as locks are rethrown untouched.
  static final RegExp _recreateReason = RegExp(
    r'not a database|malformed|disk image|version|'
    r'no current transaction|no such table|duplicate column',
    caseSensitive: false,
  );

  /// Opens the database on first access and reuses the same instance
  /// afterwards.
  ///
  /// A failed open is not cached: the next access retries instead of
  /// rethrowing the same stale error forever.
  Future<Database> get database {
    final existing = _openFuture;
    if (existing != null) {
      return existing;
    }
    final future = _open().then<Database>(
      (db) => db,
      onError: (Object error, StackTrace stackTrace) {
        // Clear the memoized future so later calls retry the open.
        _openFuture = null;
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _openFuture = future;
    return future;
  }

  Future<Database> _open() async {
    final resolvedFactory = factory ?? databaseFactory;
    final resolvedPath =
        path ??
        p.join(await resolvedFactory.getDatabasesPath(), defaultDatabaseName);

    Database db;
    try {
      db = await _openWith(resolvedFactory, resolvedPath);
    } catch (firstError) {
      // Retry once: a broken upgrade transaction (e.g. a swallowed statement
      // error leaving "no current transaction" at COMMIT) rolls back cleanly
      // and usually succeeds on the second attempt.
      try {
        db = await _openWith(resolvedFactory, resolvedPath);
      } catch (_) {
        if (!_recreateReason.hasMatch(firstError.toString())) {
          rethrow;
        }
        // The file is corrupt or was created by a newer build; start over.
        // The schema is rebuilt from scratch by `onCreate`.
        debugPrint(
          'AppDatabase: open failed ($firstError); recreating database.',
        );
        try {
          await resolvedFactory.deleteDatabase(resolvedPath);
        } catch (_) {
          // Ignore: the file may not exist or be locked.
        }
        db = await _openWith(resolvedFactory, resolvedPath);
      }
    }

    // Self-heal: guarantee every expected table exists, even when the file
    // was opened successfully but lost tables along the way (partial
    // migration, manual deletion, or an open raced past onCreate). The
    // statements are idempotent (`IF NOT EXISTS`) and cheap.
    await _ensureAllTables(db);
    return db;
  }

  Future<Database> _openWith(
    DatabaseFactory resolvedFactory,
    String resolvedPath,
  ) {
    return resolvedFactory.openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
        singleInstance: !usePrivateConnection,
      ),
    );
  }

  /// Idempotently creates any missing table; runs after every successful
  /// open.
  static Future<void> _ensureAllTables(Database db) async {
    for (final ddl in _tableDdl) {
      await db.execute(ddl);
    }
  }

  /// Complete idempotent schema: every table the app uses. Shared by
  /// [AppDatabase._onCreate] and the post-open self-heal pass.
  static const List<String> _tableDdl = <String>[
    '''
      CREATE TABLE IF NOT EXISTS $holdingsTable (
        full_symbol TEXT PRIMARY KEY,
        code TEXT NOT NULL,
        name TEXT NOT NULL,
        shares INTEGER NOT NULL,
        cost_price REAL,
        created_at INTEGER NOT NULL
      )
    ''',
    '''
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
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $aiReportsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        report_date TEXT,
        model_used TEXT,
        risk_level TEXT,
        risk_score INTEGER,
        content TEXT,
        generated_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $analysisSkillsTable (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        source TEXT NOT NULL,
        author TEXT,
        description TEXT,
        content TEXT NOT NULL,
        origin_url TEXT,
        created_at INTEGER NOT NULL,
        risk_level TEXT,
        review_summary TEXT
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $stockAnalysisReportsTable (
        full_symbol TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        content TEXT NOT NULL,
        model_used TEXT,
        skill_name TEXT,
        generated_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $backtestReportsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        full_symbol TEXT NOT NULL,
        name TEXT NOT NULL,
        strategy_text TEXT NOT NULL,
        strategy_json TEXT NOT NULL,
        result_json TEXT NOT NULL,
        model_used TEXT,
        generated_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $simAccountTable (
        id INTEGER PRIMARY KEY,
        initial_cash REAL NOT NULL,
        cash REAL NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $simPositionsTable (
        full_symbol TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        sellable_qty INTEGER NOT NULL,
        avg_cost REAL NOT NULL,
        last_buy_date TEXT NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $simTradesTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        full_symbol TEXT NOT NULL,
        name TEXT NOT NULL,
        side TEXT NOT NULL,
        price REAL NOT NULL,
        quantity INTEGER NOT NULL,
        amount REAL NOT NULL,
        fee REAL NOT NULL,
        traded_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $simEquityDailyTable (
        date TEXT PRIMARY KEY,
        total_asset REAL NOT NULL,
        cash REAL NOT NULL,
        position_value REAL NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $klineAnalysisCacheTable (
        full_symbol TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        content TEXT NOT NULL,
        model_used TEXT,
        generated_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $monitorStateTable (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $aiSimAccountTable (
        id INTEGER PRIMARY KEY,
        initial_cash REAL NOT NULL,
        cash REAL NOT NULL,
        created_at INTEGER NOT NULL,
        last_decision_at INTEGER,
        last_summary TEXT,
        last_model TEXT,
        last_error TEXT
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $aiSimPositionsTable (
        full_symbol TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        sellable_qty INTEGER NOT NULL,
        avg_cost REAL NOT NULL,
        last_buy_date TEXT NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $aiSimTradesTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        full_symbol TEXT NOT NULL,
        name TEXT NOT NULL,
        side TEXT NOT NULL,
        price REAL NOT NULL,
        quantity INTEGER NOT NULL,
        amount REAL NOT NULL,
        fee REAL NOT NULL,
        reason TEXT,
        traded_at INTEGER NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS $aiSimEquityTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        recorded_at INTEGER NOT NULL,
        total_asset REAL NOT NULL,
        cash REAL NOT NULL,
        position_value REAL NOT NULL
      )
    ''',
  ];

  static Future<void> _onCreate(Database db, int version) async {
    for (final ddl in _tableDdl) {
      await db.execute(ddl);
    }
  }

  /// Migrates databases created by older app versions.
  static Future<void> _onUpgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $analysisSkillsTable (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          source TEXT NOT NULL,
          author TEXT,
          description TEXT,
          content TEXT NOT NULL,
          origin_url TEXT,
          created_at INTEGER NOT NULL
        )
      ''');
    }
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $stockAnalysisReportsTable (
          full_symbol TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          content TEXT NOT NULL,
          model_used TEXT,
          skill_name TEXT,
          generated_at INTEGER NOT NULL
        )
      ''');
    }
    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $backtestReportsTable (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          full_symbol TEXT NOT NULL,
          name TEXT NOT NULL,
          strategy_text TEXT NOT NULL,
          strategy_json TEXT NOT NULL,
          result_json TEXT NOT NULL,
          model_used TEXT,
          generated_at INTEGER NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $simAccountTable (
          id INTEGER PRIMARY KEY,
          initial_cash REAL NOT NULL,
          cash REAL NOT NULL,
          created_at INTEGER NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $simPositionsTable (
          full_symbol TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          quantity INTEGER NOT NULL,
          sellable_qty INTEGER NOT NULL,
          avg_cost REAL NOT NULL,
          last_buy_date TEXT NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $simTradesTable (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          full_symbol TEXT NOT NULL,
          name TEXT NOT NULL,
          side TEXT NOT NULL,
          price REAL NOT NULL,
          quantity INTEGER NOT NULL,
          amount REAL NOT NULL,
          fee REAL NOT NULL,
          traded_at INTEGER NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $simEquityDailyTable (
          date TEXT PRIMARY KEY,
          total_asset REAL NOT NULL,
          cash REAL NOT NULL,
          position_value REAL NOT NULL
        )
      ''');
    }
    if (oldVersion < 5) {
      // Pre-install AI review metadata for skills. Column existence is
      // checked via PRAGMA instead of try/catch: swallowing a statement
      // error inside the open-time upgrade transaction can desync the
      // transaction state and make the final COMMIT fail with
      // "no current transaction". A missing table is left to the post-open
      // self-heal pass, which recreates it with the full schema.
      final tableInfo = await db.rawQuery(
        'PRAGMA table_info($analysisSkillsTable)',
      );
      final columns = <String>{
        for (final row in tableInfo)
          if (row['name'] is String) row['name'] as String,
      };
      if (columns.isNotEmpty && !columns.contains('risk_level')) {
        await db.execute(
          'ALTER TABLE $analysisSkillsTable ADD COLUMN risk_level TEXT',
        );
      }
      if (columns.isNotEmpty && !columns.contains('review_summary')) {
        await db.execute(
          'ALTER TABLE $analysisSkillsTable ADD COLUMN review_summary TEXT',
        );
      }
    }
    if (oldVersion < 6) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $klineAnalysisCacheTable (
          full_symbol TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          content TEXT NOT NULL,
          model_used TEXT,
          generated_at INTEGER NOT NULL
        )
      ''');
    }
    if (oldVersion < 7) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $monitorStateTable (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''');
    }
    if (oldVersion < 8) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $aiSimAccountTable (
          id INTEGER PRIMARY KEY,
          initial_cash REAL NOT NULL,
          cash REAL NOT NULL,
          created_at INTEGER NOT NULL,
          last_decision_at INTEGER,
          last_summary TEXT,
          last_model TEXT,
          last_error TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $aiSimPositionsTable (
          full_symbol TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          quantity INTEGER NOT NULL,
          sellable_qty INTEGER NOT NULL,
          avg_cost REAL NOT NULL,
          last_buy_date TEXT NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $aiSimTradesTable (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          full_symbol TEXT NOT NULL,
          name TEXT NOT NULL,
          side TEXT NOT NULL,
          price REAL NOT NULL,
          quantity INTEGER NOT NULL,
          amount REAL NOT NULL,
          fee REAL NOT NULL,
          reason TEXT,
          traded_at INTEGER NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $aiSimEquityTable (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          recorded_at INTEGER NOT NULL,
          total_asset REAL NOT NULL,
          cash REAL NOT NULL,
          position_value REAL NOT NULL
        )
      ''');
    }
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
