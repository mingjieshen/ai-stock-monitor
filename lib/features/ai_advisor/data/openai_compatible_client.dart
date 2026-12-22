import 'dart:convert';

import 'package:dio/dio.dart';

import '../../portfolio/domain/holding.dart';
import '../../portfolio/domain/quote.dart';
import '../domain/diagnosis_report.dart';
import '../domain/llm_provider_config.dart';

/// Result of a single chat completion: either the assistant [content] or a
/// sanitized [errorDescription] (API key never included).
class ChatCompletionResult {
  const ChatCompletionResult({this.content, this.errorDescription});

  final String? content;
  final String? errorDescription;
}

/// Minimal OpenAI-compatible chat completions client used for BYOK portfolio
/// diagnosis.
///
/// The client builds a structured Chinese prompt from local holdings, quotes,
/// K-line summaries and news, sends it to `{provider.baseUrl}/chat/completions`
/// and tolerantly parses the model output into a [DiagnosisReport]. Network
/// errors, non-2xx responses and malformed payloads degrade to a report with
/// `riskLevel == '未知'`, `riskScore == -1` and the error/original content kept
/// in [DiagnosisReport.rawContent]. The API key is never logged or included in
/// any error message.
class OpenAiCompatibleClient {
  OpenAiCompatibleClient({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// Timeout applied to both sending and receiving for each diagnosis call.
  static const Duration requestTimeout = Duration(seconds: 60);

  static const String _systemPrompt =
      '你是一名严谨、客观的 A 股投资顾问与组合风控分析师，擅长结合持仓成本、'
      '技术位置与消息面评估风险。请严格按照用户要求的 JSON 结构输出，不要输出'
      '多余文字。';

  static final RegExp _thinkBlock = RegExp(
    r'<think>.*?</think>',
    dotAll: true,
    caseSensitive: false,
  );
  static final RegExp _thinkTag = RegExp(r'</?think>', caseSensitive: false);
  static final RegExp _codeFence = RegExp(
    r'```(?:json)?\s*([\s\S]*?)```',
    caseSensitive: false,
  );
  static final RegExp _trailingSlashes = RegExp(r'/+$');
  static final RegExp _bearerToken = RegExp(r'Bearer\s+[A-Za-z0-9._\-]+');
  static final RegExp _oSeriesModel = RegExp(r'^o[134](?:$|[-_.])');
  static const List<String> _reportKeys = <String>[
    'riskLevel',
    'riskScore',
    'portfolioSummary',
    'newsImpacts',
    'holdingAdvices',
  ];

  /// Runs the daily portfolio diagnosis against an OpenAI-compatible provider.
  ///
  /// When [analysisFramework] is provided (skill marketplace / framework
  /// override), it replaces the default system prompt so the active analysis
  /// skill steers the methodology.
  ///
  /// Never throws: failures produce a degraded [DiagnosisReport].
  Future<DiagnosisReport> runDailyDiagnosis({
    required LlmProviderConfig provider,
    required String apiKey,
    required List<Holding> holdings,
    required Map<String, StockQuote> quotes,
    required Map<String, KlineSummary> klines,
    required List<String> latestNews,
    String? analysisFramework,
  }) async {
    final modelUsed = provider.modelName;
    final baseUrl = provider.baseUrl.trim().replaceFirst(_trailingSlashes, '');
    final key = apiKey.trim();

    if (baseUrl.isEmpty) {
      return _degradedReport(
        description: '未配置大模型接口地址（Base URL）',
        modelUsed: modelUsed,
      );
    }
    if (key.isEmpty) {
      return _degradedReport(
        description: '未配置 API Key，无法调用大模型',
        modelUsed: modelUsed,
      );
    }

    try {
      final prompt = buildDiagnosisPrompt(
        holdings: holdings,
        quotes: quotes,
        klines: klines,
        latestNews: latestNews,
      );
      final systemPrompt = _resolveSystemPrompt(analysisFramework);
      final result = await chatCompletion(
        provider: provider,
        apiKey: key,
        systemPrompt: systemPrompt,
        userPrompt: prompt,
      );
      final failure = result.errorDescription;
      if (failure != null) {
        return _degradedReport(
          description: '大模型请求失败：$failure',
          modelUsed: modelUsed,
        );
      }
      final content = result.content;
      if (content == null || content.trim().isEmpty) {
        return _degradedReport(
          description: '大模型返回内容为空或缺少 choices[0].message.content',
          modelUsed: modelUsed,
        );
      }
      return parseDiagnosisContent(content, modelUsed: modelUsed);
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      final reason = status != null ? 'HTTP $status' : error.type.name;
      return _degradedReport(
        description: _sanitizeErrorMessage('大模型请求失败：$reason', key),
        modelUsed: modelUsed,
      );
    } catch (error) {
      final reason = _sanitizeErrorMessage(error.runtimeType.toString(), key);
      return _degradedReport(
        description: '大模型诊断失败：$reason',
        modelUsed: modelUsed,
      );
    }
  }

  /// Sends a single chat completion.
  ///
  /// Never throws: on network errors, non-2xx responses or missing content a
  /// [ChatCompletionResult] with [ChatCompletionResult.errorDescription] is
  /// returned instead. The API key is never included in any error.
  Future<ChatCompletionResult> chatCompletion({
    required LlmProviderConfig provider,
    required String apiKey,
    required String systemPrompt,
    required String userPrompt,
    double? temperature,
  }) async {
    final baseUrl = provider.baseUrl.trim().replaceFirst(_trailingSlashes, '');
    final key = apiKey.trim();
    if (baseUrl.isEmpty || key.isEmpty) {
      return const ChatCompletionResult(errorDescription: '缺少 Base URL 或 API Key');
    }
    try {
      final body = <String, dynamic>{
        'model': provider.modelName,
        'messages': <Map<String, String>>[
          <String, String>{'role': 'system', 'content': systemPrompt},
          <String, String>{'role': 'user', 'content': userPrompt},
        ],
        if (_supportsTemperature(provider.modelName))
          'temperature': temperature ?? 0.7,
      };
      final response = await _dio.post<dynamic>(
        '$baseUrl/chat/completions',
        data: body,
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer $key',
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          connectTimeout: requestTimeout,
          sendTimeout: requestTimeout,
          receiveTimeout: requestTimeout,
        ),
      );
      final status = response.statusCode;
      if (status == null || status < 200 || status >= 300) {
        return ChatCompletionResult(
          errorDescription: 'HTTP ${status ?? '未知'}',
        );
      }
      return ChatCompletionResult(content: _extractContent(response.data));
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      final reason = status != null ? 'HTTP $status' : error.type.name;
      return ChatCompletionResult(
        errorDescription: _sanitizeErrorMessage(reason, key),
      );
    } catch (error) {
      return ChatCompletionResult(
        errorDescription: _sanitizeErrorMessage(
          error.runtimeType.toString(),
          key,
        ),
      );
    }
  }

  static String _resolveSystemPrompt(String? analysisFramework) {
    final framework = analysisFramework?.trim() ?? '';
    return framework.isEmpty ? _systemPrompt : framework;
  }

  /// Builds the structured Chinese diagnosis prompt.
  ///
  /// Includes each holding's quantity, cost, current price, today's P&L,
  /// cumulative P&L percentage, 30-day high/low and position relative to ma20,
  /// plus today's news and the required JSON output schema. Pure and
  /// deterministic for easy testing.
  static String buildDiagnosisPrompt({
    required List<Holding> holdings,
    required Map<String, StockQuote> quotes,
    required Map<String, KlineSummary> klines,
    required List<String> latestNews,
  }) {
    final buffer = StringBuffer();
    buffer.writeln(
      '你是一名严谨的 A 股投资顾问与组合风控分析师。请根据下面的持仓明细、'
      '实时行情、近 30 日 K 线摘要与今日关联快讯，评估组合整体风险，并为每只'
      '持仓给出操作建议。',
    );
    buffer.writeln();
    buffer.writeln('【持仓明细与盈亏】');
    if (holdings.isEmpty) {
      buffer.writeln('（当前无持仓）');
      buffer.writeln();
    } else {
      for (var i = 0; i < holdings.length; i++) {
        final holding = holdings[i];
        final quote = _lookupQuote(quotes, holding);
        final kline = _lookupKline(klines, holding);
        final cost = holding.costPrice;
        final hasCost = cost != null && cost.isFinite && cost > 0;

        buffer.writeln(
          '${i + 1}. ${holding.name}（${holding.fullSymbol}，代码 ${holding.code}）',
        );
        buffer.writeln('   - 持有数量：${holding.shares} 股');
        buffer.writeln(
          '   - 成本价：${hasCost ? '${_formatMoney(cost)} 元' : '未填成本'}',
        );
        if (quote == null) {
          buffer.writeln('   - 现价：暂无行情');
          buffer.writeln('   - 当日盈亏：暂无行情');
          buffer.writeln('   - 累计盈亏率：${hasCost ? '暂无行情' : '未填成本'}');
        } else {
          buffer.writeln(
            '   - 现价：${_formatMoney(quote.currentPrice)} 元'
            '（今日涨跌幅 ${_formatSignedPct(quote.changePercent)}）',
          );
          buffer.writeln(
            '   - 持仓市值：${_formatMoney(holding.marketValue(quote))} 元',
          );
          buffer.writeln(
            '   - 当日盈亏：${_formatSignedMoney(holding.todayPnl(quote))}',
          );
          if (hasCost) {
            buffer.writeln(
              '   - 累计盈亏：${_formatSignedMoney(holding.totalPnl(quote))}'
              '（累计盈亏率 ${_formatSignedPct(holding.totalPnlPct(quote))}）',
            );
          } else {
            buffer.writeln('   - 累计盈亏率：未填成本');
          }
        }

        if (kline == null) {
          buffer.writeln('   - 30 日 K 线：暂无 K 线数据');
        } else {
          buffer.writeln(
            '   - 30 日高低点与 ma20：30日最高 ${_formatMoney(kline.high30d)} 元，'
            '30日最低 ${_formatMoney(kline.low30d)} 元，'
            'ma20 ${_formatMoney(kline.ma20)} 元',
          );
          final current = quote?.currentPrice;
          if (current != null && current.isFinite && current > 0) {
            buffer.writeln(
              '   - ma20 相对位置：${_describeMaPosition(current, kline.ma20)}；'
              '${_describeRangePosition(current, kline)}',
            );
          } else {
            buffer.writeln('   - ma20 相对位置：暂无现价，无法判断相对 ma20 的位置');
          }
        }
        buffer.writeln();
      }
    }

    buffer.writeln('【今日关联快讯】');
    if (latestNews.isEmpty) {
      buffer.writeln('（暂无相关快讯）');
    } else {
      var index = 0;
      for (final item in latestNews) {
        final text = item.trim();
        if (text.isEmpty) {
          continue;
        }
        index++;
        buffer.writeln('$index. $text');
      }
      if (index == 0) {
        buffer.writeln('（暂无相关快讯）');
      }
    }
    buffer.writeln();

    buffer.writeln('【输出要求】');
    buffer.writeln(
      '请只输出一个合法的 JSON 对象（可以放在 ```json 代码块中），代码块之外不要'
      '输出任何内容，也不要输出额外解释或推理过程。',
    );
    buffer.writeln('JSON 结构必须严格包含以下字段：');
    buffer.writeln('{');
    buffer.writeln('  "riskLevel": "低风险/中等偏低/中等/中等偏高/高风险 之一",');
    buffer.writeln('  "riskScore": 0 到 100 的整数（数值越高代表组合风险越高）,');
    buffer.writeln('  "portfolioSummary": "对组合整体风险、仓位结构与主要矛盾的简要总结",');
    buffer.writeln('  "newsImpacts": ["今日快讯对持仓或市场的影响，1-5 条字符串"],');
    buffer.writeln('  "holdingAdvices": [');
    buffer.writeln('    {');
    buffer.writeln('      "symbol": "带市场前缀的持仓代码，如 sh518880",');
    buffer.writeln('      "name": "持仓名称",');
    buffer.writeln('      "action": "继续持有/加仓/减仓/清仓/观望 之一",');
    buffer.writeln('      "reason": "结合成本、盈亏、K 线位置与消息面的理由"');
    buffer.writeln('    }');
    buffer.writeln('  ]');
    buffer.writeln('}');
    buffer.writeln(
      '要求：必须为每一只持仓输出一条 holdingAdvices 记录；symbol 与 name 请与'
      '持仓明细保持一致；不要输出 JSON 以外的内容。',
    );
    return buffer.toString();
  }

  /// Tolerantly parses model output into a [DiagnosisReport].
  ///
  /// Handles `<think>...</think>` reasoning blocks (dotAll, non-greedy,
  /// including nested/unclosed tags), ```json fenced blocks, bare JSON
  /// surrounded by prose, missing fields, numeric strings and out-of-range
  /// `riskScore` values (clamped to `0..100`). When no JSON object can be
  /// decoded, returns a degraded report with `riskLevel == '未知'`,
  /// `riskScore == -1`, [DiagnosisReport.portfolioSummary] and
  /// [DiagnosisReport.rawContent] holding the original [content]. Never throws.
  static DiagnosisReport parseDiagnosisContent(
    String content, {
    required String modelUsed,
  }) {
    final generatedAt = DateTime.now();
    try {
      final cleaned = _stripThinkBlocks(content.replaceFirst('\uFEFF', ''));
      final jsonMap = _extractJsonObject(cleaned);
      if (jsonMap == null) {
        return DiagnosisReport(
          riskLevel: '未知',
          riskScore: -1,
          portfolioSummary: content,
          newsImpacts: const <String>[],
          holdingAdvices: const <HoldingAdvice>[],
          generatedAt: generatedAt,
          modelUsed: modelUsed,
          rawContent: content,
        );
      }
      return DiagnosisReport(
        riskLevel: _parseRiskLevel(jsonMap['riskLevel']),
        riskScore: _parseRiskScore(jsonMap['riskScore']),
        portfolioSummary: _asDisplayString(jsonMap['portfolioSummary']),
        newsImpacts: _parseNewsImpacts(jsonMap['newsImpacts']),
        holdingAdvices: _parseHoldingAdvices(jsonMap['holdingAdvices']),
        generatedAt: generatedAt,
        modelUsed: modelUsed,
      );
    } catch (_) {
      return DiagnosisReport(
        riskLevel: '未知',
        riskScore: -1,
        portfolioSummary: content,
        newsImpacts: const <String>[],
        holdingAdvices: const <HoldingAdvice>[],
        generatedAt: generatedAt,
        modelUsed: modelUsed,
        rawContent: content,
      );
    }
  }

  static DiagnosisReport _degradedReport({
    required String description,
    required String modelUsed,
  }) {
    return DiagnosisReport(
      riskLevel: '未知',
      riskScore: -1,
      portfolioSummary: description,
      newsImpacts: const <String>[],
      holdingAdvices: const <HoldingAdvice>[],
      generatedAt: DateTime.now(),
      modelUsed: modelUsed,
      rawContent: description,
    );
  }

  static String _sanitizeErrorMessage(String message, String apiKey) {
    var sanitized = message;
    if (apiKey.isNotEmpty) {
      sanitized = sanitized.replaceAll(apiKey, '***');
    }
    return sanitized.replaceAll(_bearerToken, 'Bearer ***');
  }

  static bool _supportsTemperature(String modelName) {
    final name = modelName.trim().toLowerCase();
    if (name.isEmpty) {
      return true;
    }
    if (name.contains('reasoner') || name.contains('thinking')) {
      return false;
    }
    return !_oSeriesModel.hasMatch(name);
  }

  static String? _extractContent(dynamic data) {
    dynamic payload = data;
    if (payload is String) {
      try {
        payload = jsonDecode(payload);
      } catch (_) {
        return null;
      }
    }
    if (payload is! Map) {
      return null;
    }
    final choices = payload['choices'];
    if (choices is! List || choices.isEmpty) {
      return null;
    }
    final first = choices.first;
    if (first is! Map) {
      return null;
    }
    final message = first['message'];
    if (message is! Map) {
      return null;
    }
    final content = message['content'];
    if (content is String) {
      return content;
    }
    if (content is List) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is String) {
          buffer.write(part);
        } else if (part is Map && part['text'] is String) {
          buffer.write(part['text']);
        }
      }
      return buffer.toString();
    }
    return null;
  }

  static String _stripThinkBlocks(String input) {
    var text = input;
    while (true) {
      final next = text.replaceAll(_thinkBlock, '');
      if (next == text) {
        break;
      }
      text = next;
    }
    // Drop an unclosed reasoning block (truncated output) entirely so stray
    // reasoning JSON is never mistaken for the final report.
    final openIndex = text.toLowerCase().indexOf('<think>');
    if (openIndex >= 0) {
      text = text.substring(0, openIndex);
    }
    return text.replaceAll(_thinkTag, '');
  }

  /// Extracts the first decodable JSON object from model output, tolerating
  /// `<think>` blocks, code fences and surrounding prose.
  ///
  /// Returns `null` when no JSON object can be decoded; never throws.
  static Map<String, dynamic>? extractJsonObject(String text) {
    final cleaned = _stripThinkBlocks(text.replaceFirst('\uFEFF', ''));
    final direct = _tryDecodeMap(cleaned.trim());
    if (direct != null) {
      return direct;
    }
    final scanned = _scanSegment(cleaned, _tryDecodeMap);
    if (scanned != null) {
      return scanned;
    }
    return _extractJsonObject(cleaned);
  }

  static Map<String, dynamic>? _extractJsonObject(String text) {
    Map<String, dynamic>? fallback;

    Map<String, dynamic>? evaluate(String candidate) {
      final map = _tryDecodeMap(candidate);
      if (map == null) {
        return null;
      }
      if (_hasReportKeys(map)) {
        return map;
      }
      fallback ??= map;
      return null;
    }

    for (final match in _codeFence.allMatches(text)) {
      final segment = match.group(1) ?? '';
      final direct = evaluate(segment);
      if (direct != null) {
        return direct;
      }
      final scanned = _scanSegment(segment, evaluate);
      if (scanned != null) {
        return scanned;
      }
    }

    final trimmed = text.trim();
    final direct = evaluate(trimmed);
    if (direct != null) {
      return direct;
    }

    final scanned = _scanSegment(text, evaluate);
    if (scanned != null) {
      return scanned;
    }
    return fallback;
  }

  static Map<String, dynamic>? _scanSegment(
    String segment,
    Map<String, dynamic>? Function(String candidate) evaluate,
  ) {
    if (segment.trim().isEmpty) {
      return null;
    }
    final firstBrace = segment.indexOf('{');
    final lastBrace = segment.lastIndexOf('}');
    if (firstBrace >= 0 && lastBrace > firstBrace) {
      final result = evaluate(segment.substring(firstBrace, lastBrace + 1));
      if (result != null) {
        return result;
      }
    }
    for (final candidate in _balancedObjectCandidates(segment)) {
      final result = evaluate(candidate);
      if (result != null) {
        return result;
      }
    }
    return null;
  }

  /// Yields every balanced `{...}` substring, ignoring braces inside strings.
  static Iterable<String> _balancedObjectCandidates(String text) sync* {
    for (var start = 0; start < text.length; start++) {
      if (text.codeUnitAt(start) != 0x7B) {
        continue;
      }
      var depth = 0;
      var inString = false;
      var escaped = false;
      for (var i = start; i < text.length; i++) {
        final ch = text[i];
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (ch == r'\') {
            escaped = true;
          } else if (ch == '"') {
            inString = false;
          }
          continue;
        }
        if (ch == '"') {
          inString = true;
        } else if (ch == '{') {
          depth++;
        } else if (ch == '}') {
          depth--;
          if (depth == 0) {
            yield text.substring(start, i + 1);
            break;
          }
          if (depth < 0) {
            break;
          }
        }
      }
    }
  }

  static Map<String, dynamic>? _tryDecodeMap(String candidate) {
    final trimmed = candidate.trim();
    if (trimmed.length < 2 ||
        !trimmed.startsWith('{') ||
        !trimmed.endsWith('}')) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  static bool _hasReportKeys(Map<String, dynamic> map) {
    for (final key in _reportKeys) {
      if (map.containsKey(key)) {
        return true;
      }
    }
    return false;
  }

  static String _parseRiskLevel(Object? raw) {
    final value = _asDisplayString(raw);
    return value.isEmpty ? '未知' : value;
  }

  static int _parseRiskScore(Object? raw) {
    double? value;
    if (raw is num) {
      value = raw.toDouble();
    } else if (raw is String) {
      value = double.tryParse(raw.trim());
    }
    if (value == null || !value.isFinite) {
      return -1;
    }
    final rounded = value.round();
    if (rounded < 0) {
      return 0;
    }
    if (rounded > 100) {
      return 100;
    }
    return rounded;
  }

  static List<String> _parseNewsImpacts(Object? raw) {
    final impacts = <String>[];
    if (raw is String) {
      final text = raw.trim();
      if (text.isNotEmpty) {
        impacts.add(text);
      }
      return impacts;
    }
    if (raw is! List) {
      return impacts;
    }
    for (final item in raw) {
      final text = _asDisplayString(item);
      if (text.isNotEmpty) {
        impacts.add(text);
      }
    }
    return impacts;
  }

  static List<HoldingAdvice> _parseHoldingAdvices(Object? raw) {
    final advices = <HoldingAdvice>[];
    if (raw is! List) {
      return advices;
    }
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final symbol = _firstNonEmpty(<Object?>[
        item['symbol'],
        item['code'],
        item['fullSymbol'],
        item['full_symbol'],
      ]);
      final name = _asDisplayString(item['name']);
      final action = _asDisplayString(item['action']);
      final reason = _asDisplayString(item['reason']);
      if (symbol.isEmpty && name.isEmpty && action.isEmpty && reason.isEmpty) {
        continue;
      }
      advices.add(
        HoldingAdvice(
          symbol: symbol,
          name: name,
          action: action,
          reason: reason,
        ),
      );
    }
    return advices;
  }

  static String _firstNonEmpty(List<Object?> values) {
    for (final value in values) {
      final text = _asDisplayString(value);
      if (text.isNotEmpty) {
        return text;
      }
    }
    return '';
  }

  static String _asDisplayString(Object? value) {
    if (value is String) {
      return value.trim();
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    if (value is Map) {
      for (final key in const <String>[
        'text',
        'impact',
        'content',
        'title',
        'summary',
      ]) {
        final text = _asDisplayString(value[key]);
        if (text.isNotEmpty) {
          return text;
        }
      }
    }
    return '';
  }

  static StockQuote? _lookupQuote(
    Map<String, StockQuote> quotes,
    Holding holding,
  ) {
    final full = holding.fullSymbol;
    final direct =
        quotes[full] ??
        quotes[full.toLowerCase()] ??
        quotes[full.toUpperCase()] ??
        quotes[holding.code];
    if (direct != null) {
      return direct;
    }
    for (final quote in quotes.values) {
      if (quote.fullSymbol.toLowerCase() == full.toLowerCase() ||
          quote.code == holding.code) {
        return quote;
      }
    }
    return null;
  }

  static KlineSummary? _lookupKline(
    Map<String, KlineSummary> klines,
    Holding holding,
  ) {
    final full = holding.fullSymbol;
    final direct =
        klines[full] ??
        klines[full.toLowerCase()] ??
        klines[full.toUpperCase()] ??
        klines[holding.code];
    if (direct != null) {
      return direct;
    }
    for (final entry in klines.entries) {
      final key = entry.key.toLowerCase();
      if (key == full.toLowerCase() || key == holding.code.toLowerCase()) {
        return entry.value;
      }
    }
    return null;
  }

  static String _describeMaPosition(double current, double ma20) {
    if (!current.isFinite || !ma20.isFinite || ma20 <= 0) {
      return 'ma20 数据无效';
    }
    final diffPct = (current - ma20) / ma20 * 100;
    if (diffPct.abs() < 0.005) {
      return '现价与 ma20 基本持平';
    }
    if (diffPct > 0) {
      return '现价位于 ma20 上方 ${diffPct.toStringAsFixed(2)}%';
    }
    return '现价位于 ma20 下方 ${diffPct.abs().toStringAsFixed(2)}%';
  }

  static String _describeRangePosition(double current, KlineSummary kline) {
    final high = kline.high30d;
    final low = kline.low30d;
    if (!high.isFinite || !low.isFinite || high <= low) {
      return '30 日区间数据无效';
    }
    final pct = (current - low) / (high - low) * 100;
    if (pct > 100) {
      return '已突破 30 日高点';
    }
    if (pct < 0) {
      return '已跌破 30 日低点';
    }
    return '处于 30 日区间 ${pct.toStringAsFixed(1)}% 位置';
  }

  static String _formatMoney(double value) {
    if (!value.isFinite) {
      return '0.00';
    }
    final normalized = value.abs() < 0.005 ? 0.0 : value;
    return normalized.toStringAsFixed(2);
  }

  static String _formatSignedNumber(double value) {
    if (!value.isFinite) {
      return '0.00';
    }
    final normalized = value.abs() < 0.005 ? 0.0 : value;
    final sign = normalized > 0 ? '+' : (normalized < 0 ? '-' : '');
    return '$sign${normalized.abs().toStringAsFixed(2)}';
  }

  static String _formatSignedMoney(double value) {
    return '${_formatSignedNumber(value)} 元';
  }

  static String _formatSignedPct(double value) {
    return '${_formatSignedNumber(value)}%';
  }
}
