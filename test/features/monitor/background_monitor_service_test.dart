import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/constants/llm_presets.dart';
import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/llm_settings_repository.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/openai_compatible_client.dart';
import 'package:ai_stock_monitor/features/ai_advisor/domain/llm_provider_config.dart';
import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/monitor/domain/volatility_evaluator.dart';
import 'package:ai_stock_monitor/features/monitor/services/background_monitor_service.dart';
import 'package:ai_stock_monitor/features/monitor/services/notification_service.dart';
import 'package:ai_stock_monitor/features/portfolio/data/portfolio_repository.dart';
import 'package:ai_stock_monitor/features/portfolio/data/tencent_quote_client.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/ai_sim_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/ai_sim_settings_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/services/ai_sim_trader.dart';

/// Quote feed that returns the configured price per symbol and counts calls.
class _FakeQuoteClient extends TencentQuoteClient {
  _FakeQuoteClient(this.prices);

  /// Current price per full symbol.
  final Map<String, double> prices;
  int calls = 0;

  @override
  Future<Map<String, StockQuote>> fetchBatchQuotes(List<String> symbols) async {
    calls++;
    return <String, StockQuote>{
      for (final symbol in symbols) symbol: _quote(symbol, prices[symbol] ?? 0),
    };
  }

  @override
  Future<List<KlineBar>> fetchDailyKline(
    String fullSymbol, {
    int count = 120,
  }) async {
    return const <KlineBar>[];
  }

  static StockQuote _quote(String symbol, double price) {
    final code = symbol.length > 2 ? symbol.substring(2) : symbol;
    // prevClose is fixed at 1.00 so changePercent tracks the price moves.
    return StockQuote(
      fullSymbol: symbol,
      code: code,
      name: '测试股票',
      currentPrice: price,
      prevClose: 1.00,
      openPrice: 1.00,
      highPrice: price,
      lowPrice: price,
      changePercent: (price - 1.00) / 1.00 * 100,
      updatedAt: DateTime(2026, 12, 18, 10, 30),
    );
  }
}

/// In-memory LLM settings (never touches flutter_secure_storage).
class _InMemoryLlmSettingsRepository extends LlmSettingsRepository {
  final Map<LlmProviderId, String> apiKeys = <LlmProviderId, String>{};

  @override
  Future<LlmProviderId> getActiveProviderId() async => LlmProviderId.deepseek;

  @override
  Future<String?> getApiKey(LlmProviderId id) async => apiKeys[id];

  @override
  Future<LlmProviderConfig> getActiveProviderConfig() async =>
      llmPresetById(LlmProviderId.deepseek);
}

/// LLM client stub returning a canned response.
class _FakeLlmClient extends OpenAiCompatibleClient {
  _FakeLlmClient(this.content);

  final String content;
  int calls = 0;

  @override
  Future<ChatCompletionResult> chatCompletion({
    required LlmProviderConfig provider,
    required String apiKey,
    required String systemPrompt,
    required String userPrompt,
    double? temperature,
  }) async {
    calls++;
    return ChatCompletionResult(content: content);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test(
      'a restarted service keeps the rapid-move baseline and does not re-fire '
      'alerts already emitted today', () async {
    final appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    addTearDown(appDatabase.close);
    final repository = PortfolioRepository(appDatabase);
    await repository.upsertHolding(
      Holding(
        fullSymbol: 'sh515400',
        code: '515400',
        name: '大数据ETF',
        shares: 100,
        costPrice: 1.00, // neutral: take-profit / stop-loss never trigger
        createdAt: DateTime(2026, 12, 18, 9, 30),
      ),
    );

    final config = const MonitorConfig(
      intervalMinutes: 5,
      onlyTradingHours: false,
    );
    final now = DateTime(2026, 12, 18, 10, 30); // Friday, trading session

    BackgroundMonitorService buildService(_FakeQuoteClient client) {
      return BackgroundMonitorService(
        repository: repository,
        quoteClient: client,
        evaluator: VolatilityEvaluator(),
        notificationService: NotificationService(),
        configProvider: () => config,
        now: () => now,
      );
    }

    Future<List<String>> alertTypes() async {
      final logs = await repository.getAlertLogs();
      return <String>[
        for (final log in logs)
          if (log['alert_type'] is String) log['alert_type'] as String,
      ];
    }

    // Cycle 1 (old isolate): baseline, no moves against prevClose 1.00.
    final client1 = _FakeQuoteClient(<String, double>{'sh515400': 1.00});
    final service1 = buildService(client1);
    await service1.runMonitorCycle();
    expect(client1.calls, 1);
    expect(await alertTypes(), isEmpty);

    // Cycle 2: +3% → rapid surge and daily surge both fire.
    client1.prices['sh515400'] = 1.03;
    await service1.runMonitorCycle();
    expect(
      await alertTypes(),
      unorderedEquals(<String>['rapidSurge', 'dailySurge']),
    );

    // Simulate the OEM ROM killing the background isolate: a brand-new
    // service built from the persisted state.
    final client2 = _FakeQuoteClient(<String, double>{'sh515400': 1.03});
    final service2 = buildService(client2);
    await service2.restorePersistedState();

    // Cycle 3 (new isolate): same price → nothing re-fires thanks to the
    // restored cooldown table.
    await service2.runMonitorCycle();
    expect(client2.calls, 1);
    expect(
      await alertTypes(),
      unorderedEquals(<String>['rapidSurge', 'dailySurge']),
    );

    // Cycle 4: -4.85% from the restored 1.03 baseline → rapid drop fires
    // (proves the previous-quote snapshot survived the restart).
    client2.prices['sh515400'] = 0.98;
    await service2.runMonitorCycle();
    expect(
      await alertTypes(),
      unorderedEquals(<String>['rapidSurge', 'dailySurge', 'rapidDrop']),
    );
  });

  test('a trading-hours poll cycle runs the enabled AI paper-trading trader',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ai_sim_enabled': true,
    });
    final appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    addTearDown(appDatabase.close);
    final now = DateTime(2026, 12, 18, 10, 30); // Friday trading session
    final aiRepository = AiSimRepository(appDatabase);
    final client = _FakeQuoteClient(<String, double>{
      'sh600036': 40.0,
      'sh000001': 3200.0,
    });
    final llmSettings = _InMemoryLlmSettingsRepository();
    llmSettings.apiKeys[LlmProviderId.deepseek] = 'sk-test';
    final llm = _FakeLlmClient(
      '{"analysis":"小仓位试多","actions":[{"side":"buy","symbol":"sh600036",'
      '"quantity":100,"reason":"测试"}]}',
    );
    final trader = AiSimTrader(
      repository: aiRepository,
      quoteClient: client,
      llmSettings: llmSettings,
      settingsRepository: AiSimSettingsRepository(),
      llmClient: llm,
      now: () => now,
    );
    final config = const MonitorConfig(
      intervalMinutes: 5,
      onlyTradingHours: false,
    );
    final service = BackgroundMonitorService(
      repository: PortfolioRepository(appDatabase),
      quoteClient: client,
      evaluator: VolatilityEvaluator(),
      notificationService: NotificationService(),
      configProvider: () => config,
      aiSimTrader: trader,
      now: () => now,
    );

    await service.runMonitorCycle();

    // The background checks (including the AI sim) run unawaited; wait until
    // the whole AI cycle (trades → equity point → decision summary) finished.
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    var account = await aiRepository.getOrCreateAccount();
    while (account.lastSummary != '小仓位试多' &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      account = await aiRepository.getOrCreateAccount();
    }
    expect(account.lastSummary, '小仓位试多');
    final trades = await aiRepository.getTrades();
    expect(llm.calls, 1);
    expect(trades.single.fullSymbol, 'sh600036');
    expect(trades.single.quantity, 100);
    expect(trades.single.reason, '测试');
  });
}
