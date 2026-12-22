import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/database/app_database.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tempDir;
  late String dbPath;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('lingxi_db_test');
    dbPath = p.join(tempDir.path, 'test.db');
  });

  tearDown(() async {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {
      // Ignore lock races on Windows.
    }
  });

  AppDatabase openAppDatabase() =>
      AppDatabase(factory: databaseFactoryFfi, path: dbPath);

  test('fresh open creates all expected tables', () async {
    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    final rows = await db.query('sqlite_master', where: "type = 'table'");
    final names = rows.map((row) => row['name']).toSet();
    for (final table in const <String>[
      AppDatabase.holdingsTable,
      AppDatabase.alertLogsTable,
      AppDatabase.aiReportsTable,
      AppDatabase.analysisSkillsTable,
      AppDatabase.stockAnalysisReportsTable,
      AppDatabase.backtestReportsTable,
      AppDatabase.simAccountTable,
      AppDatabase.simPositionsTable,
      AppDatabase.simTradesTable,
      AppDatabase.simEquityDailyTable,
      AppDatabase.aiSimAccountTable,
      AppDatabase.aiSimPositionsTable,
      AppDatabase.aiSimTradesTable,
      AppDatabase.aiSimEquityTable,
    ]) {
      expect(names, contains(table), reason: 'missing table $table');
    }
    await appDatabase.close();
  });

  test('self-heals a database that lost its tables after creation', () async {
    // Simulate the broken device state: the file exists with the current
    // version number but contains no tables at all.
    final broken = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(version: AppDatabase.schemaVersion),
    );
    await broken.close();

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    // Both an old (v1) and a new (v4) table must exist after the heal pass.
    expect(await db.query(AppDatabase.holdingsTable), isEmpty);
    expect(await db.query(AppDatabase.simAccountTable), isEmpty);
    expect(await db.query(AppDatabase.analysisSkillsTable), isEmpty);
    await appDatabase.close();
  });

  test('recreates a database with a newer version (downgrade protection)',
      () async {
    final newer = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(version: 99),
    );
    await newer.close();

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    // Opening must not throw and the schema must be rebuilt from scratch.
    expect(await db.query(AppDatabase.holdingsTable), isEmpty);
    await appDatabase.close();
  });

  test('recreates a corrupt database file instead of failing forever',
      () async {
    // A file that is not a valid SQLite database at all.
    File(dbPath).writeAsStringSync('this is not a sqlite database');

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    expect(await db.query(AppDatabase.holdingsTable), isEmpty);
    await appDatabase.close();
  });

  test(
      'usePrivateConnection isolates this AppDatabase from the process-wide '
      'single-instance registry (closing one does not break the other)',
      () async {
    final original = AppDatabase.usePrivateConnection;
    AppDatabase.usePrivateConnection = true;
    addTearDown(() => AppDatabase.usePrivateConnection = original);

    // Two independent AppDatabase objects pointing at the same file — the
    // shape of the UI engine + foreground-service engine setup.
    final a = openAppDatabase();
    final b = openAppDatabase();
    final dbA = await a.database;
    final dbB = await b.database;

    await dbA.insert(AppDatabase.holdingsTable, <String, Object?>{
      'full_symbol': 'sh518880',
      'code': '518880',
      'name': '黄金ETF华安',
      'shares': 100,
      'cost_price': 7.5,
      'created_at': 1,
    });

    // Closing the first connection must not affect the second one. With the
    // shared single-instance registry this throws database_closed.
    await a.close();
    final rows = await dbB.query(AppDatabase.holdingsTable);
    expect(rows.single['name'], '黄金ETF华安');

    await b.close();
  });

  test('a failed open is not cached: the next access retries and succeeds',
      () async {
    // Block the database's parent directory with a regular file so the very
    // first open fails.
    final blocker = File(p.join(tempDir.path, 'blocked'));
    blocker.writeAsStringSync('x');
    final blockedPath = p.join(blocker.path, 'test.db');

    final appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: blockedPath,
    );
    await expectLater(appDatabase.database, throwsA(anything));

    // Unblock and retry: the memoized failed future must have been cleared.
    blocker.deleteSync();
    Directory(blocker.path).createSync();
    final db = await appDatabase.database;
    expect(await db.query(AppDatabase.holdingsTable), isEmpty);
    await appDatabase.close();
  });

  test('existing data survives the post-open heal pass', () async {
    final appDatabase = openAppDatabase();
    var db = await appDatabase.database;
    await db.insert(AppDatabase.holdingsTable, <String, Object?>{
      'full_symbol': 'sh518880',
      'code': '518880',
      'name': '黄金ETF华安',
      'shares': 100,
      'cost_price': 7.5,
      'created_at': 1,
    });
    await appDatabase.close();

    final reopened = openAppDatabase();
    db = await reopened.database;
    final rows = await db.query(AppDatabase.holdingsTable);
    expect(rows.single['name'], '黄金ETF华安');
    await reopened.close();
  });

  test('v4 database gains skill review columns on upgrade', () async {
    // Simulate a pre-v5 analysis_skills table (no review columns).
    final old = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE analysis_skills (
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
        },
      ),
    );
    await old.close();

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    await db.insert(AppDatabase.analysisSkillsTable, <String, Object?>{
      'id': 'x',
      'name': 'n',
      'source': 'github',
      'content': 'c',
      'created_at': 1,
      'risk_level': '高',
      'review_summary': 's',
    });
    final rows = await db.query(AppDatabase.analysisSkillsTable);
    expect(rows.single['risk_level'], '高');
    expect(rows.single['review_summary'], 's');
    await appDatabase.close();
  });

  test('v5 database gains the K-line analysis cache table on upgrade',
      () async {
    // Simulate a v5 database without the cache table.
    final old = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(version: 5),
    );
    await old.close();

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    await db.insert(AppDatabase.klineAnalysisCacheTable, <String, Object?>{
      'full_symbol': 'sh600519',
      'name': '贵州茅台',
      'content': '解读',
      'generated_at': 1,
    });
    final rows = await db.query(AppDatabase.klineAnalysisCacheTable);
    expect(rows.single['content'], '解读');
    await appDatabase.close();
  });

  test('v7 database gains the AI paper-trading tables on upgrade', () async {
    // Simulate a v7 database created before the AI sim feature.
    final old = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(version: 7),
    );
    await old.close();

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    await db.insert(AppDatabase.aiSimAccountTable, <String, Object?>{
      'id': 1,
      'initial_cash': 100000.0,
      'cash': 100000.0,
      'created_at': 1,
    });
    await db.insert(AppDatabase.aiSimTradesTable, <String, Object?>{
      'full_symbol': 'sh600036',
      'name': '招商银行',
      'side': 'buy',
      'price': 40.0,
      'quantity': 100,
      'amount': 4000.0,
      'fee': 5.0,
      'reason': '放量突破',
      'traded_at': 1,
    });
    expect(await db.query(AppDatabase.aiSimPositionsTable), isEmpty);
    expect(await db.query(AppDatabase.aiSimEquityTable), isEmpty);
    await appDatabase.close();
  });

  test('upgrade survives a v4 file whose skills table already has the '
      'review columns (self-heal state)', () async {
    // Simulates a database healed by an earlier build: version 4 with an
    // analysis_skills table that already carries the v5 columns. The old
    // migration ALTERed blindly inside a try/catch, desyncing the upgrade
    // transaction and failing the open with "no current transaction".
    final old = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE analysis_skills (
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
          ''');
        },
      ),
    );
    await old.close();

    final appDatabase = openAppDatabase();
    final db = await appDatabase.database;
    // Opening must succeed and the upgraded schema must be queryable.
    await db.insert(AppDatabase.analysisSkillsTable, <String, Object?>{
      'id': 'x',
      'name': 'n',
      'source': 'github',
      'content': 'c',
      'created_at': 1,
      'risk_level': '低',
    });
    expect(await db.query(AppDatabase.klineAnalysisCacheTable), isEmpty);
    await appDatabase.close();
  });
}
