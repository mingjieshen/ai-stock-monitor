import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/kline_analysis/data/kline_analysis_cache_repository.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late KlineAnalysisCacheRepository repository;

  setUp(() {
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    repository = KlineAnalysisCacheRepository(appDatabase);
  });

  tearDown(() async {
    await appDatabase.close();
  });

  test('upsert and get round-trip with generation time', () async {
    expect(await repository.get('sh600519'), isNull);

    final generatedAt = DateTime(2026, 12, 19, 10, 30);
    await repository.upsert(
      fullSymbol: 'sh600519',
      name: '贵州茅台',
      content: '今天的K线是一根阳线…',
      modelUsed: 'deepseek-chat',
      generatedAt: generatedAt,
    );

    final row = await repository.get('sh600519');
    expect(row, isNotNull);
    expect(row!['content'], '今天的K线是一根阳线…');
    expect(row['model_used'], 'deepseek-chat');
    expect(
      DateTime.fromMillisecondsSinceEpoch(
        (row['generated_at'] as num).toInt(),
      ),
      generatedAt,
    );
  });

  test('re-upserting replaces the cached summary (one row per symbol)', () {
    final cache = repository;
    return () async {
      await cache.upsert(
        fullSymbol: 'sh600519',
        name: '贵州茅台',
        content: '旧解读',
      );
      await cache.upsert(
        fullSymbol: 'sh600519',
        name: '贵州茅台',
        content: '新解读',
      );
      final row = await cache.get('sh600519');
      expect(row!['content'], '新解读');
    }();
  });
}
