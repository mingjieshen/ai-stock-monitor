import 'package:flutter/foundation.dart';

import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/domain/llm_provider_config.dart';
import '../../stock_analysis/data/stock_news_search_client.dart';

/// Generates a one-line AI explanation for rapid-move alerts (急涨/急跌).
///
/// The explanation is based on the latest news headlines for the stock and is
/// meant to be appended to the alert as a follow-up notification. Generation
/// is throttled to once per hour per stock so a volatile day cannot flood the
/// LLM with calls.
class AlertInsightService {
  AlertInsightService({
    OpenAiCompatibleClient? client,
    StockNewsSearchClient? newsClient,
    DateTime Function()? now,
  }) : _client = client ?? OpenAiCompatibleClient(),
       _news = newsClient ?? StockNewsSearchClient(),
       _now = now ?? DateTime.now;

  final OpenAiCompatibleClient _client;
  final StockNewsSearchClient _news;
  final DateTime Function() _now;

  /// Minimum interval between two insight generations for the same stock.
  static const Duration cooldown = Duration(minutes: 60);

  /// Latest generation time per 6-digit code (in-memory; resets on restart).
  final Map<String, DateTime> _lastGeneratedAt = <String, DateTime>{};

  static const String _systemPrompt =
      '你是 A 股盘中异动速评助手。请用一句话(不超过50字)从消息面、资金面或'
      '市场情绪角度给出这次异动最可能的原因,直接输出这句话,不要任何前缀、'
      '引号或解释。';

  /// Whether an insight for [code] was generated within the last [cooldown].
  bool isCoolingDown(String code) {
    final last = _lastGeneratedAt[code];
    if (last == null) {
      return false;
    }
    return _now().difference(last) < cooldown;
  }

  /// Marks an insight attempt for [code] now; used both internally and by
  /// tests to simulate the cooldown.
  void markGenerated(String code) {
    _lastGeneratedAt[code] = _now();
  }

  /// Builds the prompt for one rapid-move alert.
  static String buildPrompt({
    required String name,
    required String code,
    required String alertMessage,
    required List<String> newsTitles,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('【盘中异动】$name($code):$alertMessage');
    buffer.writeln();
    buffer.writeln('【今日相关资讯标题】');
    if (newsTitles.isEmpty) {
      buffer.writeln('（暂无）');
    } else {
      for (final title in newsTitles) {
        buffer.writeln('- $title');
      }
    }
    buffer.writeln();
    buffer.writeln('请分析这次异动最可能的原因,只输出一句不超过50字的话。');
    return buffer.toString();
  }

  /// Fetches recent news and generates the insight. Returns `null` when the
  /// stock is cooling down or the LLM call fails; never throws.
  Future<String?> generate({
    required LlmProviderConfig provider,
    required String apiKey,
    required String name,
    required String code,
    required String alertMessage,
  }) async {
    if (isCoolingDown(code)) {
      return null;
    }
    markGenerated(code);
    try {
      final news = await _news.searchNews('$name $code', pageSize: 6);
      final titles = <String>[
        for (final item in news.take(5))
          if (item.title.trim().isNotEmpty) item.title.trim(),
      ];
      final result = await _client.chatCompletion(
        provider: provider,
        apiKey: apiKey,
        systemPrompt: _systemPrompt,
        userPrompt: buildPrompt(
          name: name,
          code: code,
          alertMessage: alertMessage,
          newsTitles: titles,
        ),
        temperature: 0.4,
      );
      return cleanContent(result.content);
    } catch (_) {
      return null;
    }
  }

  /// Trims model noise: quotes, fences, newlines; truncates to 120 chars.
  @visibleForTesting
  static String? cleanContent(String? content) {
    if (content == null) {
      return null;
    }
    var text = content
        .replaceAll('\uFEFF', '')
        .replaceAll(RegExp(r'```[a-zA-Z]*'), '')
        .replaceAll('```', '')
        .trim();
    text = text
        .replaceAll(RegExp(r'[\n\r]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.startsWith('"') && text.endsWith('"')) {
      text = text.substring(1, text.length - 1).trim();
    }
    if (text.isEmpty) {
      return null;
    }
    if (text.length > 120) {
      return '${text.substring(0, 120)}…';
    }
    return text;
  }
}
