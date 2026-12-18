import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_stock_monitor/core/constants/llm_presets.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/llm_settings_repository.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/market_news_client.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/openai_compatible_client.dart';
import 'package:ai_stock_monitor/features/ai_advisor/domain/llm_provider_config.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Holding _goldHolding({double? costPrice = 7.20}) => Holding(
  fullSymbol: 'sh518880',
  code: '518880',
  name: '黄金ETF华安',
  shares: 1000,
  costPrice: costPrice,
  createdAt: DateTime(2026, 12, 1),
);

Holding _maotaiHolding() => Holding(
  fullSymbol: 'sh600519',
  code: '600519',
  name: '贵州茅台',
  shares: 100,
  costPrice: 1500.0,
  createdAt: DateTime(2026, 12, 1),
);

StockQuote _goldQuote() => StockQuote(
  fullSymbol: 'sh518880',
  code: '518880',
  name: '黄金ETF华安',
  currentPrice: 7.60,
  prevClose: 7.557,
  openPrice: 7.594,
  highPrice: 7.603,
  lowPrice: 7.591,
  changePercent: 0.57,
  updatedAt: DateTime(2026, 12, 18, 9, 42, 16),
);

const KlineSummary _goldKline = KlineSummary(
  high30d: 7.80,
  low30d: 7.10,
  ma20: 7.45,
  recentCloses: <double>[7.10, 7.45, 7.60],
);

ResponseBody _jsonResponse(Object payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>[Headers.jsonContentType],
    },
  );
}

class _RecordedRequest {
  _RecordedRequest(this.options, this.body);

  final RequestOptions options;
  final String? body;
}

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this.responder);

  final FutureOr<ResponseBody> Function(RequestOptions options) responder;
  final List<_RecordedRequest> requests = <_RecordedRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    String? body;
    if (requestStream != null) {
      final chunks = await requestStream.toList();
      final bytes = <int>[];
      for (final chunk in chunks) {
        bytes.addAll(chunk);
      }
      body = utf8.decode(bytes);
    } else if (options.data != null) {
      body = options.data is String
          ? options.data as String
          : jsonEncode(options.data);
    }
    requests.add(_RecordedRequest(options, body));
    return await responder(options);
  }

  @override
  void close({bool force = false}) {}
}

class _InMemorySecureStorage extends FlutterSecureStorage {
  _InMemorySecureStorage();

  final Map<String, String> data = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

class _ThrowingSecureStorage extends FlutterSecureStorage {
  _ThrowingSecureStorage();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw StateError('platform channel unavailable');
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw StateError('platform channel unavailable');
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw StateError('platform channel unavailable');
  }
}

void main() {
  group('OpenAiCompatibleClient.parseDiagnosisContent', () {
    test('extracts structured DiagnosisReport from DeepSeek response with <think> and markdown fences', () {
      const rawContent =
          '<think>用户持有黄金ETF和大数据ETF，今日欧洲网络攻击发酵...</think>\n```json\n{\n  "riskLevel": "中等偏低",\n  "riskScore": 38,\n  "portfolioSummary": "攻守兼备，黄金对冲了科技波动",\n  "newsImpacts": ["欧洲网络攻击事件提升黄金与网络安全板块关注度"],\n  "holdingAdvices": [\n    {"symbol": "sh518880", "name": "黄金ETF华安", "action": "继续持有", "reason": "处于7.60元支撑平台上方"}\n  ]\n}\n```\n';
      final report = OpenAiCompatibleClient.parseDiagnosisContent(
        rawContent,
        modelUsed: 'deepseek-reasoner',
      );
      expect(report.riskLevel, '中等偏低');
      expect(report.riskScore, 38);
      expect(report.holdingAdvices.first.action, '继续持有');
      expect(report.portfolioSummary, '攻守兼备，黄金对冲了科技波动');
      expect(report.newsImpacts, <String>['欧洲网络攻击事件提升黄金与网络安全板块关注度']);
      expect(report.holdingAdvices, hasLength(1));
      expect(report.holdingAdvices.first.symbol, 'sh518880');
      expect(report.holdingAdvices.first.name, '黄金ETF华安');
      expect(report.holdingAdvices.first.reason, '处于7.60元支撑平台上方');
      expect(report.modelUsed, 'deepseek-reasoner');
      expect(report.rawContent, isNull);
    });

    test(
      'parses bare JSON surrounded by prose and code fences without language',
      () {
        const bareRaw =
            '以下是今日组合诊断结果：\n'
            '{"riskLevel":"低风险","riskScore":20,"portfolioSummary":"仓位稳健",'
            '"newsImpacts":["利好黄金"],'
            '"holdingAdvices":[{"symbol":"sh518880","name":"黄金ETF华安",'
            '"action":"继续持有","reason":"趋势向上"}]}\n'
            '以上仅供参考，不构成投资建议。';
        final bare = OpenAiCompatibleClient.parseDiagnosisContent(
          bareRaw,
          modelUsed: 'qwen-plus',
        );
        expect(bare.riskLevel, '低风险');
        expect(bare.riskScore, 20);
        expect(bare.portfolioSummary, '仓位稳健');
        expect(bare.holdingAdvices.single.action, '继续持有');
        expect(bare.modelUsed, 'qwen-plus');

        const plainFence =
            '```\n{"riskLevel":"中等","riskScore":50,"portfolioSummary":"中性",'
            '"newsImpacts":[],"holdingAdvices":[]}\n```';
        final fenced = OpenAiCompatibleClient.parseDiagnosisContent(
          plainFence,
          modelUsed: 'gpt-4o-mini',
        );
        expect(fenced.riskLevel, '中等');
        expect(fenced.riskScore, 50);

        const upperFence =
            '```JSON\n{"riskLevel":"中等偏高","riskScore":68,'
            '"portfolioSummary":"偏激进"}\n```';
        final upper = OpenAiCompatibleClient.parseDiagnosisContent(
          upperFence,
          modelUsed: 'gpt-4o-mini',
        );
        expect(upper.riskLevel, '中等偏高');
        expect(upper.riskScore, 68);
        expect(upper.newsImpacts, isEmpty);
        expect(upper.holdingAdvices, isEmpty);
      },
    );

    test('finds the JSON report even when prose contains brace noise', () {
      const raw =
          '注意 {这里不是JSON}，正式结果如下：'
          '{"riskLevel":"中等偏高","riskScore":72,"portfolioSummary":"科技仓位偏重",'
          '"newsImpacts":["网络安全事件"],'
          '"holdingAdvices":[{"symbol":"sz300454","name":"深信服",'
          '"action":"减仓","reason":"跌破ma20"}]}';
      final report = OpenAiCompatibleClient.parseDiagnosisContent(
        raw,
        modelUsed: 'deepseek-chat',
      );
      expect(report.riskLevel, '中等偏高');
      expect(report.riskScore, 72);
      expect(report.holdingAdvices.single.symbol, 'sz300454');
      expect(report.holdingAdvices.single.action, '减仓');
    });

    test('degrades gracefully when response contains no parsable JSON', () {
      const raw = '模型今天只输出了一段分析文字，没有返回 JSON。';
      final report = OpenAiCompatibleClient.parseDiagnosisContent(
        raw,
        modelUsed: 'deepseek-chat',
      );
      expect(report.riskLevel, '未知');
      expect(report.riskScore, -1);
      expect(report.portfolioSummary, raw);
      expect(report.rawContent, raw);
      expect(report.newsImpacts, isEmpty);
      expect(report.holdingAdvices, isEmpty);
      expect(report.modelUsed, 'deepseek-chat');
      expect(report.generatedAt, isA<DateTime>());
    });

    test('clamps riskScore into 0..100 and accepts numeric strings', () {
      final tooHigh = OpenAiCompatibleClient.parseDiagnosisContent(
        '{"riskLevel":"高风险","riskScore":150,"portfolioSummary":"x"}',
        modelUsed: 'deepseek-chat',
      );
      expect(tooHigh.riskScore, 100);

      final tooLow = OpenAiCompatibleClient.parseDiagnosisContent(
        '{"riskLevel":"低风险","riskScore":-5,"portfolioSummary":"x"}',
        modelUsed: 'deepseek-chat',
      );
      expect(tooLow.riskScore, 0);

      final numericString = OpenAiCompatibleClient.parseDiagnosisContent(
        '{"riskLevel":"低风险","riskScore":"38","portfolioSummary":"x"}',
        modelUsed: 'deepseek-chat',
      );
      expect(numericString.riskScore, 38);

      final fractional = OpenAiCompatibleClient.parseDiagnosisContent(
        '{"riskLevel":"低风险","riskScore":38.6,"portfolioSummary":"x"}',
        modelUsed: 'deepseek-chat',
      );
      expect(fractional.riskScore, 39);

      final invalid = OpenAiCompatibleClient.parseDiagnosisContent(
        '{"riskLevel":"低风险","riskScore":"abc","portfolioSummary":"x"}',
        modelUsed: 'deepseek-chat',
      );
      expect(invalid.riskScore, -1);
    });

    test('strips nested multiline <think> blocks so reasoning JSON never leaks into report', () {
      const raw =
          '<THINK>\n先分析：\n'
          '<think>内部推理 {"riskLevel":"高风险","riskScore":99}</think>\n'
          '继续思考...\n</THINK>\n'
          '```json\n'
          '{"riskLevel":"中等","riskScore":55,"portfolioSummary":"嵌套思考后的结论",'
          '"newsImpacts":["消息面平稳"],"holdingAdvices":[]}\n'
          '```\n';
      final report = OpenAiCompatibleClient.parseDiagnosisContent(
        raw,
        modelUsed: 'deepseek-reasoner',
      );
      expect(report.riskLevel, '中等');
      expect(report.riskScore, 55);
      expect(report.portfolioSummary, '嵌套思考后的结论');
      expect(report.newsImpacts, <String>['消息面平稳']);
    });

    test('applies defaults for missing or malformed fields', () {
      final report = OpenAiCompatibleClient.parseDiagnosisContent(
        'prefix {"portfolioSummary":"仅总结","newsImpacts":["有效影响",124,null,""],'
        '"holdingAdvices":[{"symbol":"sh518880"},{"name":"无代码","action":null},'
        '"not-a-map"]} suffix',
        modelUsed: 'moonshot-v1-8k',
      );
      expect(report.riskLevel, '未知');
      expect(report.riskScore, -1);
      expect(report.portfolioSummary, '仅总结');
      expect(report.newsImpacts, <String>['有效影响', '124']);
      expect(report.holdingAdvices, hasLength(2));
      expect(report.holdingAdvices.first.symbol, 'sh518880');
      expect(report.holdingAdvices.first.name, '');
      expect(report.holdingAdvices.first.action, '');
      expect(report.holdingAdvices.first.reason, '');
      expect(report.holdingAdvices[1].name, '无代码');
      expect(report.rawContent, isNull);
    });
  });

  group('OpenAiCompatibleClient.buildDiagnosisPrompt', () {
    test(
      'includes holdings, PnL, 30d kline position, news and JSON output schema',
      () {
        final prompt = OpenAiCompatibleClient.buildDiagnosisPrompt(
          holdings: <Holding>[_goldHolding()],
          quotes: <String, StockQuote>{'sh518880': _goldQuote()},
          klines: <String, KlineSummary>{'sh518880': _goldKline},
          latestNews: <String>['欧洲网络攻击事件提升黄金与网络安全板块关注度'],
        );
        expect(prompt, contains('黄金ETF华安'));
        expect(prompt, contains('sh518880'));
        expect(prompt, contains('持有数量：1000 股'));
        expect(prompt, contains('成本价：7.20 元'));
        expect(prompt, contains('现价：7.60 元'));
        expect(prompt, contains('当日盈亏：+43.00 元'));
        expect(prompt, contains('累计盈亏率'));
        expect(prompt, contains('+5.56%'));
        expect(prompt, contains('30日最高 7.80 元'));
        expect(prompt, contains('30日最低 7.10 元'));
        expect(prompt, contains('ma20 7.45 元'));
        expect(prompt, contains('上方 2.01%'));
        expect(prompt, contains('欧洲网络攻击事件提升黄金与网络安全板块关注度'));
        expect(prompt, contains('"riskLevel"'));
        expect(prompt, contains('"riskScore"'));
        expect(prompt, contains('"portfolioSummary"'));
        expect(prompt, contains('"newsImpacts"'));
        expect(prompt, contains('"holdingAdvices"'));
        expect(prompt, contains('"symbol"'));
        expect(prompt, contains('"name"'));
        expect(prompt, contains('"action"'));
        expect(prompt, contains('"reason"'));
      },
    );

    test(
      'marks missing cost price and missing quote/kline data gracefully',
      () {
        final prompt = OpenAiCompatibleClient.buildDiagnosisPrompt(
          holdings: <Holding>[_goldHolding(costPrice: null)],
          quotes: const <String, StockQuote>{},
          klines: const <String, KlineSummary>{},
          latestNews: const <String>[],
        );
        expect(prompt, contains('未填成本'));
        expect(prompt, contains('暂无行情'));
        expect(prompt, contains('暂无 K 线数据'));
        expect(prompt, contains('暂无相关快讯'));
        expect(prompt, contains('黄金ETF华安'));
      },
    );

    test('computes negative cumulative PnL percentage from cost price', () {
      final prompt = OpenAiCompatibleClient.buildDiagnosisPrompt(
        holdings: <Holding>[_goldHolding(costPrice: 8.00)],
        quotes: <String, StockQuote>{'sh518880': _goldQuote()},
        klines: <String, KlineSummary>{'sh518880': _goldKline},
        latestNews: const <String>[],
      );
      expect(prompt, contains('-5.00%'));
      expect(prompt, contains('-400.00 元'));
    });
  });

  group('OpenAiCompatibleClient.runDailyDiagnosis', () {
    test('posts OpenAI-compatible request, omits temperature for reasoner and parses content', () async {
      final adapter = _FakeHttpClientAdapter((options) {
        return _jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'role': 'assistant',
                'content':
                    '<think>推理过程</think>\n```json\n'
                    '{"riskLevel":"中等偏低","riskScore":38,"portfolioSummary":"攻守兼备",'
                    '"newsImpacts":["黄金受关注"],'
                    '"holdingAdvices":[{"symbol":"sh518880","name":"黄金ETF华安",'
                    '"action":"继续持有","reason":"支撑上方"}]}\n```',
              },
            },
          ],
        });
      });
      final client = OpenAiCompatibleClient(
        dio: Dio()..httpClientAdapter = adapter,
      );
      const apiKey = 'sk-test-secret-key';
      final provider = llmPresetById(LlmProviderId.deepseek)
          .copyWith(modelName: 'deepseek-reasoner');

      final report = await client.runDailyDiagnosis(
        provider: provider,
        apiKey: apiKey,
        holdings: <Holding>[_goldHolding()],
        quotes: <String, StockQuote>{'sh518880': _goldQuote()},
        klines: <String, KlineSummary>{'sh518880': _goldKline},
        latestNews: <String>['欧洲网络攻击事件提升黄金与网络安全板块关注度'],
      );

      expect(report.riskLevel, '中等偏低');
      expect(report.riskScore, 38);
      expect(report.modelUsed, 'deepseek-reasoner');
      expect(report.holdingAdvices.single.action, '继续持有');
      expect(report.rawContent, isNull);

      expect(adapter.requests, hasLength(1));
      final request = adapter.requests.single;
      expect(
        request.options.uri.toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(request.options.method, 'POST');
      expect(request.options.connectTimeout, const Duration(seconds: 60));
      expect(request.options.receiveTimeout, const Duration(seconds: 60));
      expect(request.options.sendTimeout, const Duration(seconds: 60));
      final authHeader = request.options.headers.entries
          .firstWhere((e) => e.key.toLowerCase() == 'authorization')
          .value;
      expect(authHeader, 'Bearer $apiKey');

      final body = jsonDecode(request.body!) as Map<String, dynamic>;
      expect(body['model'], 'deepseek-reasoner');
      expect(body.containsKey('temperature'), isFalse);
      final messages = body['messages'] as List<dynamic>;
      expect(messages, hasLength(2));
      expect((messages[0] as Map<String, dynamic>)['role'], 'system');
      expect((messages[1] as Map<String, dynamic>)['role'], 'user');
      expect(
        (messages[1] as Map<String, dynamic>)['content'] as String,
        contains('黄金ETF华安'),
      );
    });

    test('sends temperature 0.7 for non-reasoner models', () async {
      final adapter = _FakeHttpClientAdapter((options) {
        return _jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'content':
                    '{"riskLevel":"低风险","riskScore":15,'
                    '"portfolioSummary":"稳健","newsImpacts":[],'
                    '"holdingAdvices":[]}',
              },
            },
          ],
        });
      });
      final client = OpenAiCompatibleClient(
        dio: Dio()..httpClientAdapter = adapter,
      );
      final report = await client.runDailyDiagnosis(
        provider: llmPresetById(LlmProviderId.openai),
        apiKey: 'sk-openai-test',
        holdings: <Holding>[_goldHolding()],
        quotes: <String, StockQuote>{'sh518880': _goldQuote()},
        klines: const <String, KlineSummary>{},
        latestNews: const <String>[],
      );
      expect(report.riskLevel, '低风险');
      expect(report.riskScore, 15);
      final body =
          jsonDecode(adapter.requests.single.body!) as Map<String, dynamic>;
      expect(body['model'], 'gpt-4o-mini');
      expect(body['temperature'], 0.7);
      expect(
        adapter.requests.single.options.uri.toString(),
        'https://api.openai.com/v1/chat/completions',
      );
    });

    test('returns degraded report on non-2xx without leaking apiKey', () async {
      const apiKey = 'sk-test-secret-key';
      final adapter = _FakeHttpClientAdapter((options) {
        return _jsonResponse(<String, dynamic>{
          'error': <String, dynamic>{
            'message': 'Incorrect API key provided: $apiKey',
          },
        }, statusCode: 401);
      });
      final client = OpenAiCompatibleClient(
        dio: Dio()..httpClientAdapter = adapter,
      );
      final report = await client.runDailyDiagnosis(
        provider: llmPresetById(LlmProviderId.deepseek),
        apiKey: apiKey,
        holdings: <Holding>[_goldHolding()],
        quotes: <String, StockQuote>{'sh518880': _goldQuote()},
        klines: <String, KlineSummary>{'sh518880': _goldKline},
        latestNews: const <String>[],
      );
      expect(report.riskLevel, '未知');
      expect(report.riskScore, -1);
      expect(report.modelUsed, 'deepseek-chat');
      expect(report.rawContent, isNotNull);
      expect(report.rawContent, contains('401'));
      expect(report.rawContent, isNot(contains(apiKey)));
      expect(report.portfolioSummary, isNot(contains(apiKey)));
      expect(report.holdingAdvices, isEmpty);
      expect(report.newsImpacts, isEmpty);
    });

    test(
      'returns degraded report on network failure without leaking apiKey',
      () async {
        const apiKey = 'sk-network-secret';
        final adapter = _FakeHttpClientAdapter((options) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
            message: 'socket failed with Authorization: Bearer $apiKey',
          );
        });
        final client = OpenAiCompatibleClient(
          dio: Dio()..httpClientAdapter = adapter,
        );
        final report = await client.runDailyDiagnosis(
          provider: llmPresetById(LlmProviderId.qwen),
          apiKey: apiKey,
          holdings: <Holding>[_goldHolding()],
          quotes: const <String, StockQuote>{},
          klines: const <String, KlineSummary>{},
          latestNews: const <String>[],
        );
        expect(report.riskLevel, '未知');
        expect(report.riskScore, -1);
        expect(report.rawContent, isNotNull);
        expect(report.rawContent, contains('connectionError'));
        expect(report.rawContent, isNot(contains(apiKey)));
        expect(report.portfolioSummary, isNot(contains(apiKey)));
      },
    );

    test(
      'returns degraded report when response payload is malformed',
      () async {
        final adapter = _FakeHttpClientAdapter((options) {
          return _jsonResponse(<String, dynamic>{'choices': <dynamic>[]});
        });
        final client = OpenAiCompatibleClient(
          dio: Dio()..httpClientAdapter = adapter,
        );
        final report = await client.runDailyDiagnosis(
          provider: llmPresetById(LlmProviderId.kimi),
          apiKey: 'sk-kimi-test',
          holdings: <Holding>[_goldHolding()],
          quotes: const <String, StockQuote>{},
          klines: const <String, KlineSummary>{},
          latestNews: const <String>[],
        );
        expect(report.riskLevel, '未知');
        expect(report.riskScore, -1);
        expect(report.rawContent, isNotNull);
        expect(report.rawContent, isNotEmpty);
      },
    );

    test('short-circuits with degraded report when apiKey is empty', () async {
      final adapter = _FakeHttpClientAdapter((options) {
        return _jsonResponse(<String, dynamic>{});
      });
      final client = OpenAiCompatibleClient(
        dio: Dio()..httpClientAdapter = adapter,
      );
      final report = await client.runDailyDiagnosis(
        provider: llmPresetById(LlmProviderId.deepseek),
        apiKey: '   ',
        holdings: <Holding>[_goldHolding()],
        quotes: const <String, StockQuote>{},
        klines: const <String, KlineSummary>{},
        latestNews: const <String>[],
      );
      expect(report.riskLevel, '未知');
      expect(report.riskScore, -1);
      expect(adapter.requests, isEmpty);
    });
  });

  group('LLM presets and settings repository', () {
    test(
      'llmPresets contains all providers with expected endpoints and models',
      () {
        expect(
          llmPresets.map((p) => p.id).toSet(),
          LlmProviderId.values.toSet(),
        );
        final deepseek = llmPresetById(LlmProviderId.deepseek);
        expect(deepseek.baseUrl, 'https://api.deepseek.com/v1');
        expect(
          deepseek.availableModels,
          containsAll(<String>['deepseek-chat', 'deepseek-reasoner']),
        );
        final qwen = llmPresetById(LlmProviderId.qwen);
        expect(
          qwen.baseUrl,
          'https://dashscope.aliyuncs.com/compatible-mode/v1',
        );
        expect(
          qwen.availableModels,
          containsAll(<String>['qwen-plus', 'qwen-max']),
        );
        final kimi = llmPresetById(LlmProviderId.kimi);
        expect(kimi.baseUrl, 'https://api.moonshot.cn/v1');
        expect(
          kimi.availableModels,
          containsAll(<String>['moonshot-v1-8k', 'moonshot-v1-32k']),
        );
        final openai = llmPresetById(LlmProviderId.openai);
        expect(openai.baseUrl, 'https://api.openai.com/v1');
        expect(
          openai.availableModels,
          containsAll(<String>['gpt-4o-mini', 'gpt-4o']),
        );
        final custom = llmPresetById(LlmProviderId.custom);
        expect(custom.baseUrl, isEmpty);
        expect(custom.modelName, isEmpty);
        expect(custom.availableModels, isEmpty);
      },
    );

    test(
      'persists active provider, api keys and custom config via storage',
      () async {
        final storage = _InMemorySecureStorage();
        final repo = LlmSettingsRepository(storage: storage);

        expect(await repo.getActiveProviderId(), LlmProviderId.deepseek);
        expect(await repo.getApiKey(LlmProviderId.deepseek), isNull);
        expect(await repo.getCustomBaseUrl(), isEmpty);
        expect(await repo.getCustomModelName(), isEmpty);

        await repo.setActiveProviderId(LlmProviderId.kimi);
        expect(await repo.getActiveProviderId(), LlmProviderId.kimi);
        expect(storage.data['llm_active_provider'], 'kimi');
        expect((await repo.getActiveProviderConfig()).id, LlmProviderId.kimi);

        await repo.setApiKey(LlmProviderId.deepseek, '  sk-deepseek-test  ');
        expect(storage.data['llm_api_key_deepseek'], 'sk-deepseek-test');
        expect(
          await repo.getApiKey(LlmProviderId.deepseek),
          'sk-deepseek-test',
        );
        expect(await repo.getApiKey(LlmProviderId.kimi), isNull);

        await repo.setApiKey(LlmProviderId.deepseek, '   ');
        expect(storage.data.containsKey('llm_api_key_deepseek'), isFalse);
        expect(await repo.getApiKey(LlmProviderId.deepseek), isNull);

        await repo.setActiveProviderId(LlmProviderId.custom);
        await repo.setCustomBaseUrl(' https://llm.example.com/v1/ ');
        await repo.setCustomModelName(' my-model ');
        await repo.setApiKey(LlmProviderId.custom, 'sk-custom');
        final customConfig = await repo.getActiveProviderConfig();
        expect(customConfig.id, LlmProviderId.custom);
        expect(customConfig.baseUrl, 'https://llm.example.com/v1/');
        expect(customConfig.modelName, 'my-model');
        expect(customConfig.availableModels, <String>['my-model']);
        expect(await repo.getApiKey(LlmProviderId.custom), 'sk-custom');
      },
    );

    test('falls back to safe defaults when secure storage throws', () async {
      final repo = LlmSettingsRepository(storage: _ThrowingSecureStorage());
      expect(await repo.getActiveProviderId(), LlmProviderId.deepseek);
      expect(await repo.getApiKey(LlmProviderId.deepseek), isNull);
      expect(await repo.getCustomBaseUrl(), isEmpty);
      expect(await repo.getCustomModelName(), isEmpty);
      final config = await repo.getActiveProviderConfig();
      expect(config.id, LlmProviderId.deepseek);
      expect(config.baseUrl, 'https://api.deepseek.com/v1');
      await expectLater(
        repo.setActiveProviderId(LlmProviderId.openai),
        completes,
      );
      await expectLater(
        repo.setApiKey(LlmProviderId.openai, 'sk-x'),
        completes,
      );
      await expectLater(repo.setCustomBaseUrl('https://x'), completes);
      await expectLater(repo.setCustomModelName('m'), completes);
    });
  });

  group('MarketNewsClient', () {
    const fastNewsSample =
        '{"req_trace":"1766000000000","code":"1","message":"success",'
        '"data":{"sortEnd":"123","index":1,"total":3,"size":3,'
        '"fastNewsList":['
        '{"code":"1","title":"欧洲网络攻击事件发酵","summary":"摘要1",'
        '"showTime":"2026-12-18 14:31:12","stockList":["1.518880"]},'
        '{"code":"2","title":"央行开展逆回购操作","summary":"摘要2",'
        '"showTime":"2026-12-18 14:28:57","stockList":[]},'
        '{"code":"3","title":"","summary":"仅有摘要的快讯",'
        '"showTime":"2026-12-18 14:24:08","stockList":[]}'
        ']}}';

    const announcementSample =
        '{"data":{"list":['
        '{"art_code":"AN1","title":"贵州茅台:2026年中期权益分派实施公告",'
        '"codes":[{"stock_code":"600519","short_name":"贵州茅台"}],'
        '"notice_date":"2026-12-12 00:00:00"},'
        '{"art_code":"AN2","title":"贵州茅台:第五届董事会决议公告",'
        '"codes":[{"stock_code":"600519","short_name":"贵州茅台"}]},'
        '{"art_code":"AN3","title":"平安银行:投资者关系管理信息",'
        '"codes":[{"stock_code":"000001","short_name":"平安银行"}]},'
        '{"art_code":"AN4","title":"关于518880基金分红事项的公告",'
        '"codes":[]}'
        '],"page_index":1,"page_size":5,"total_hits":4},"error":"","success":1}';

    test('extracts 7x24 fast news titles from Eastmoney payload', () {
      expect(MarketNewsClient.extractFastNewsTitles(fastNewsSample), <String>[
        '欧洲网络攻击事件发酵',
        '央行开展逆回购操作',
        '仅有摘要的快讯',
      ]);
      expect(
        MarketNewsClient.extractFastNewsTitles(jsonDecode(fastNewsSample)),
        hasLength(3),
      );
      expect(MarketNewsClient.extractFastNewsTitles('not-json'), isEmpty);
      expect(
        MarketNewsClient.extractFastNewsTitles(<String, dynamic>{
          'code': '0',
          'data': <String, dynamic>{'fastNewsList': <dynamic>[]},
        }),
        isEmpty,
      );
      expect(
        MarketNewsClient.extractFastNewsTitles(<String, dynamic>{
          'code': '1',
          'data': 'unexpected',
        }),
        isEmpty,
      );
    });

    test('filters announcement titles by holding name or code keywords', () {
      final maotai = MarketNewsClient.extractAnnouncementTitles(
        announcementSample,
        name: '贵州茅台',
        code: '600519',
      );
      expect(maotai, <String>['贵州茅台:2026年中期权益分派实施公告', '贵州茅台:第五届董事会决议公告']);

      final pingan = MarketNewsClient.extractAnnouncementTitles(
        jsonDecode(announcementSample),
        name: '平安银行',
        code: '000001',
      );
      expect(pingan, <String>['平安银行:投资者关系管理信息']);

      final byCode = MarketNewsClient.extractAnnouncementTitles(
        announcementSample,
        name: '黄金ETF华安',
        code: '518880',
      );
      expect(byCode, <String>['关于518880基金分红事项的公告']);

      expect(
        MarketNewsClient.extractAnnouncementTitles(
          'garbage',
          name: '贵州茅台',
          code: '600519',
        ),
        isEmpty,
      );
      expect(
        MarketNewsClient.extractAnnouncementTitles(
          <String, dynamic>{'success': 0, 'data': <String, dynamic>{}},
          name: '贵州茅台',
          code: '600519',
        ),
        isEmpty,
      );
    });

    test('merges fast news and filtered announcements, deduplicates and limits to 30', () async {
      final fastTitles = <String>[
        for (var i = 1; i <= 27; i++) '快讯 $i',
        '贵州茅台:2026年中期权益分派实施公告',
        '快讯 28',
        '快讯 29',
      ];
      final adapter = _FakeHttpClientAdapter((options) {
        final path = options.uri.path;
        if (path.contains('getFastNewsList')) {
          return _jsonResponse(<String, dynamic>{
            'code': '1',
            'data': <String, dynamic>{
              'fastNewsList': <dynamic>[
                for (final title in fastTitles)
                  <String, dynamic>{'title': title},
              ],
            },
          });
        }
        if (path.contains('/api/security/ann')) {
          final stock = options.uri.queryParameters['stock_list'];
          if (stock == '600519') {
            return _jsonResponse(<String, dynamic>{
              'success': 1,
              'data': <String, dynamic>{
                'list': <dynamic>[
                  <String, dynamic>{'title': '贵州茅台:2026年中期权益分派实施公告'},
                  <String, dynamic>{'title': '贵州茅台:第五届董事会决议公告'},
                  <String, dynamic>{'title': '平安银行:投资者关系管理信息'},
                ],
              },
            });
          }
          return _jsonResponse(<String, dynamic>{
            'success': 1,
            'data': <String, dynamic>{'list': <dynamic>[]},
          });
        }
        return _jsonResponse(<String, dynamic>{});
      });
      final client = MarketNewsClient(dio: Dio()..httpClientAdapter = adapter);

      final news = await client.fetchLatestNews(<Holding>[
        _maotaiHolding(),
        _goldHolding(),
      ]);

      expect(news, hasLength(30));
      expect(news.toSet().length, news.length);
      expect(news, contains('贵州茅台:2026年中期权益分派实施公告'));
      expect(news, contains('贵州茅台:第五届董事会决议公告'));
      expect(news, isNot(contains('平安银行:投资者关系管理信息')));
      expect(news, isNot(contains('快讯 29')));
      expect(news.where((t) => t == '贵州茅台:2026年中期权益分派实施公告'), hasLength(1));

      expect(adapter.requests, hasLength(3));
      final fastRequest = adapter.requests.firstWhere(
        (r) => r.options.uri.path.contains('getFastNewsList'),
      );
      expect(fastRequest.options.uri.queryParameters['pageSize'], '50');
      expect(fastRequest.options.uri.queryParameters['biz'], 'web_724');
      expect(fastRequest.options.uri.queryParameters['fastColumn'], '102');
      final annRequests = adapter.requests
          .where((r) => r.options.uri.path.contains('/api/security/ann'))
          .toList();
      expect(
        annRequests
            .map((r) => r.options.uri.queryParameters['stock_list'])
            .toSet(),
        <String>{'600519', '518880'},
      );
    });

    test('keeps announcements when fast news request fails', () async {
      final adapter = _FakeHttpClientAdapter((options) {
        if (options.uri.path.contains('getFastNewsList')) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          );
        }
        return _jsonResponse(<String, dynamic>{
          'success': 1,
          'data': <String, dynamic>{
            'list': <dynamic>[
              <String, dynamic>{'title': '贵州茅台:2026年中期权益分派实施公告'},
            ],
          },
        });
      });
      final client = MarketNewsClient(dio: Dio()..httpClientAdapter = adapter);
      final news = await client.fetchLatestNews(<Holding>[_maotaiHolding()]);
      expect(news, <String>['贵州茅台:2026年中期权益分派实施公告']);
    });

    test(
      'returns empty list on network errors or malformed responses',
      () async {
        final failingClient = MarketNewsClient(
          dio: Dio()
            ..httpClientAdapter = _FakeHttpClientAdapter((options) {
              throw DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
              );
            }),
        );
        expect(
          await failingClient.fetchLatestNews(<Holding>[_maotaiHolding()]),
          isEmpty,
        );

        final htmlClient = MarketNewsClient(
          dio: Dio()
            ..httpClientAdapter = _FakeHttpClientAdapter((options) {
              return ResponseBody.fromString(
                '<html>unavailable</html>',
                200,
                headers: <String, List<String>>{
                  Headers.contentTypeHeader: <String>[Headers.jsonContentType],
                },
              );
            }),
        );
        expect(
          await htmlClient.fetchLatestNews(<Holding>[_maotaiHolding()]),
          isEmpty,
        );
      },
    );
  });
}
