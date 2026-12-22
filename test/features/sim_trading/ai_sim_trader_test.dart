import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/constants/llm_presets.dart';
import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/llm_settings_repository.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/openai_compatible_client.dart';
import 'package:ai_stock_monitor/features/ai_advisor/domain/llm_provider_config.dart';
import 'package:ai_stock_monitor/features/portfolio/data/tencent_quote_client.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/ai_sim_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/ai_sim_settings_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/services/ai_sim_trader.dart';

/// In-memory LLM settings (never touches flutter_secure_storage).
class _InMemoryLlmSettingsRepository extends LlmSettingsRepository {
  LlmProviderId activeProviderId = LlmProviderId.deepseek;
  final Map<LlmProviderId, String> apiKeys = <LlmProviderId, String>{};

  @override
  Future<LlmProviderId> getActiveProviderId() async => activeProviderId;

  @override
  Future<String?> getApiKey(LlmProviderId id) async => apiKeys[id];

  @override
  Future<LlmProviderConfig> getActiveProviderConfig() async {
    return llmPresetById(activeProviderId);
  }
}

/// LLM client stub returning a canned [ChatCompletionResult].
class _FakeLlmClient extends OpenAiCompatibleClient {
  _FakeLlmClient(this.result);

  ChatCompletionResult result;
  int calls = 0;
  String lastPrompt = '';

  @override
  Future<ChatCompletionResult> chatCompletion({
    required LlmProviderConfig provider,
    required String apiKey,
    required String systemPrompt,
    required String userPrompt,
    double? temperature,
  }) async {
    calls++;
    lastPrompt = userPrompt;
    return result;
  }
}

/// Quote feed returning quotes only for the configured symbols.
class _FakeQuoteClient extends TencentQuoteClient {
  _FakeQuoteClient(this.prices);

  final Map<String, double> prices;
  int batchCalls = 0;
  int klineCalls = 0;

  static const Map<String, String> _names = <String, String>{
    'sh600036': '招商银行',
    'sh601318': '中国平安',
    'sh000001': '上证指数',
    'sh000300': '沪深300',
  };

  @override
  Future<Map<String, StockQuote>> fetchBatchQuotes(
    List<String> symbols,
  ) async {
    batchCalls++;
    final result = <String, StockQuote>{};
    for (final symbol in symbols) {
      final price = prices[symbol];
      if (price == null) {
        continue;
      }
      result[symbol] = StockQuote(
        fullSymbol: symbol,
        code: symbol.length > 2 ? symbol.substring(2) : symbol,
        name: _names[symbol] ?? '测试股票',
        currentPrice: price,
        prevClose: price,
        openPrice: price,
        highPrice: price,
        lowPrice: price,
        changePercent: 0.5,
        updatedAt: DateTime(2026, 12, 18, 10, 30),
        volume: 10000,
        limitUpPrice: price * 1.1,
        limitDownPrice: price * 0.9,
      );
    }
    return result;
  }

  @override
  Future<List<KlineBar>> fetchDailyKline(
    String fullSymbol, {
    int count = 120,
  }) async {
    klineCalls++;
    return <KlineBar>[
      for (var i = 0; i < 25; i++)
        KlineBar(
          date: DateTime(2026, 11, 1).add(Duration(days: i)),
          open: 9.5 + i * 0.02,
          close: 9.5 + i * 0.02,
          high: 9.5 + i * 0.02,
          low: 9.5 + i * 0.02,
          volume: 1000,
        ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  // Friday, 10:30 — inside an A-share trading session.
  final now = DateTime(2026, 12, 18, 10, 30);

  late AppDatabase appDatabase;
  late AiSimRepository repository;
  late _InMemoryLlmSettingsRepository llmSettings;
  late _FakeLlmClient llm;
  late _FakeQuoteClient quotes;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ai_sim_enabled': true,
    });
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    repository = AiSimRepository(appDatabase);
    llmSettings = _InMemoryLlmSettingsRepository();
    llmSettings.apiKeys[LlmProviderId.deepseek] = 'sk-test';
    llm = _FakeLlmClient(
      const ChatCompletionResult(
        content: '{"analysis":"观望","actions":[]}',
      ),
    );
    quotes = _FakeQuoteClient(<String, double>{
      'sh600036': 40.0,
      'sh000001': 3200.0,
    });
  });

  tearDown(() async {
    await appDatabase.close();
  });

  AiSimTrader buildTrader() {
    return AiSimTrader(
      repository: repository,
      quoteClient: quotes,
      llmSettings: llmSettings,
      settingsRepository: AiSimSettingsRepository(),
      llmClient: llm,
      now: () => now,
    );
  }

  test('switch off → skipped without touching the LLM', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final result = await buildTrader().runCycle(at: now);
    expect(result.status, AiSimCycleStatus.skippedDisabled);
    expect(llm.calls, 0);
    expect(await repository.getTrades(), isEmpty);
  });

  test('outside trading hours → skipped without touching the LLM', () async {
    // Saturday.
    final result = await buildTrader().runCycle(at: DateTime(2026, 12, 19, 10, 30));
    expect(result.status, AiSimCycleStatus.skippedOutsideTradingHours);
    expect(llm.calls, 0);
  });

  test('missing API key → skipped without touching the LLM', () async {
    llmSettings.apiKeys.clear();
    final result = await buildTrader().runCycle(at: now);
    expect(result.status, AiSimCycleStatus.skippedNoLlm);
    expect(llm.calls, 0);
  });

  test('a buy decision is executed, persisted and appended to the curve',
      () async {
    llm.result = const ChatCompletionResult(
      content:
          '{"analysis":"银行护盘，小仓位试多","actions":[{"side":"buy",'
          '"symbol":"600036","quantity":200,"reason":"放量突破"}]}',
    );
    final trader = buildTrader();
    final result = await trader.runCycle(at: now);

    expect(result.status, AiSimCycleStatus.executed);
    expect(result.message, 'AI 已执行：买入 招商银行 200 股');
    expect(llm.calls, 1);
    expect(llm.lastPrompt, contains('【AI 模拟盘账户】'));
    expect(llm.lastPrompt, contains('初始资金 100000.00 元'));
    expect(llm.lastPrompt, contains('sh600036 招商银行'));
    expect(llm.lastPrompt, contains('5日'));
    expect(quotes.klineCalls, 24); // candidate pool daily context

    final trades = await repository.getTrades();
    expect(trades.single.isBuy, isTrue);
    expect(trades.single.fullSymbol, 'sh600036');
    expect(trades.single.quantity, 200);
    expect(trades.single.price, 40);
    expect(trades.single.reason, '放量突破');

    final account = await repository.getOrCreateAccount();
    // 100,000 - 8,000 - max(8000*0.00025, 5).
    expect(account.cash, closeTo(91995, 1e-6));
    expect(account.lastDecisionAt, now);
    expect(account.lastSummary, '银行护盘，小仓位试多');
    expect(account.lastModel, 'deepseek-chat');
    expect(account.lastError, isNull);

    final positions = await repository.getPositions();
    expect(positions.single.quantity, 200);
    expect(positions.single.sellableQty, 0);

    final points = await repository.getEquityPoints();
    expect(points.length, 2);
    expect(points.last.totalAsset, closeTo(99995, 1e-6));
    expect(points.last.positionValue, closeTo(8000, 1e-6));

    // A second run within the minimum gap is skipped without calling the LLM.
    final again = await trader.runCycle(at: now.add(const Duration(seconds: 20)));
    expect(again.status, AiSimCycleStatus.skippedTooSoon);
    expect(llm.calls, 1);
  });

  test('LLM failures are recorded, do not block the next cycle, and clear on '
      'success', () async {
    llm.result = const ChatCompletionResult(errorDescription: 'HTTP 401');
    final trader = buildTrader();
    var result = await trader.runCycle(at: now);

    expect(result.status, AiSimCycleStatus.failed);
    expect(result.message, contains('HTTP 401'));
    var account = await repository.getOrCreateAccount();
    expect(account.lastError, contains('HTTP 401'));
    expect(account.lastDecisionAt, isNull);
    expect(await repository.getTrades(), isEmpty);
    expect((await repository.getEquityPoints()).length, 1);

    // Retrying right away works (failures don't consume the decision gap).
    llm.result = const ChatCompletionResult(
      content: '{"analysis":"继续观望","actions":[]}',
    );
    result = await trader.runCycle(at: now);
    expect(result.status, AiSimCycleStatus.executed);
    expect(result.message, 'AI 本轮选择观望，没有交易');
    account = await repository.getOrCreateAccount();
    expect(account.lastError, isNull);
    expect(account.lastSummary, '继续观望');
    expect((await repository.getEquityPoints()).length, 2);
    expect(await repository.getTrades(), isEmpty);
  });

  test('unparseable LLM output is a recorded failure', () async {
    llm.result = const ChatCompletionResult(content: '今天我不知道该怎么操作');
    final result = await buildTrader().runCycle(at: now);
    expect(result.status, AiSimCycleStatus.failed);
    expect(result.message, contains('无法解析'));
    final account = await repository.getOrCreateAccount();
    expect(account.lastError, contains('无法解析'));
    expect(await repository.getTrades(), isEmpty);
  });

  test('a buy for a symbol with no live quote is skipped safely', () async {
    llm.result = const ChatCompletionResult(
      content:
          '{"analysis":"试试冷门股","actions":[{"side":"buy",'
          '"symbol":"sh601888","quantity":100,"reason":"猜测"}]}',
    );
    final result = await buildTrader().runCycle(at: now);
    expect(result.status, AiSimCycleStatus.executed);
    expect(result.execution!.steps, isEmpty);
    expect(result.message, 'AI 本轮选择观望，没有交易');
    expect(await repository.getTrades(), isEmpty);
    final account = await repository.getOrCreateAccount();
    expect(account.cash, 100000);
  });
}
