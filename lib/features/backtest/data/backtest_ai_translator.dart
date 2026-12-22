import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/domain/llm_provider_config.dart';
import '../domain/backtest_strategy.dart';

/// Result of translating a natural-language strategy into backtestable rules.
class TranslatedStrategy {
  const TranslatedStrategy({this.strategy, this.error});

  final BacktestStrategy? strategy;
  final String? error;
}

/// Turns a user's Chinese strategy description into a [BacktestStrategy] via
/// the configured OpenAI-compatible model.
///
/// The model is constrained to a small rule vocabulary the local engine can
/// evaluate; failures degrade to a [TranslatedStrategy] with an [error]
/// instead of throwing.
class BacktestAiTranslator {
  BacktestAiTranslator({OpenAiCompatibleClient? client})
    : _client = client ?? OpenAiCompatibleClient();

  final OpenAiCompatibleClient _client;

  static const String _systemPrompt =
      '你是一名严谨的量化策略编译器,负责把用户用中文描述的交易策略翻译成可回测的'
      '技术规则 JSON。你只能使用下面列出的规则类型,规则参数必须是整数或小数,'
      '不要编造不存在的规则类型。';

  static String buildSystemPrompt() => _systemPrompt;

  /// Builds the user prompt describing the stock and the user's strategy.
  static String buildUserPrompt({
    required String name,
    required String code,
    required String strategyText,
    required int years,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('请把下面的交易策略翻译成可回测的规则 JSON。');
    buffer.writeln();
    buffer.writeln('【标的】$name($code)');
    buffer.writeln('【回测周期】最近 $years 年(日线)');
    buffer.writeln('【用户策略】$strategyText');
    buffer.writeln();
    buffer.writeln('【允许的规则类型】');
    buffer.writeln(
      '1. "type": "ma_cross" 均线交叉:参数 fast(快线周期)、slow(慢线周期)、'
      'direction("golden" 金叉上穿 / "dead" 死叉下穿)',
    );
    buffer.writeln(
      '2. "type": "price_ma" 价格与均线:参数 period(均线周期)、'
      'direction("above" 收盘价高于均线 / "below" 低于均线)',
    );
    buffer.writeln(
      '3. "type": "rsi" RSI 指标:参数 period(周期,默认14)、threshold(阈值)、'
      'direction("below" 低于阈值 / "above" 高于阈值)',
    );
    buffer.writeln(
      '4. "type": "macd" MACD 指标:参数 direction("golden" DIF上穿DEA金叉 / '
      '"dead" 死叉)',
    );
    buffer.writeln(
      '5. "type": "breakout" 突破:参数 period(如20表示20日)、'
      'direction("up" 收盘价创N日新高 / "down" 跌破N日低点)',
    );
    buffer.writeln();
    buffer.writeln('【翻译规则】');
    buffer.writeln(
      '- 输出格式:{"buy": [买入条件数组], "sell": [卖出条件数组]},'
      '同一数组内的多个条件是与(AND)关系。',
    );
    buffer.writeln(
      '- 策略同时满足买入即全仓买入、满足卖出即全部卖出,信号按收盘价判断并成交;'
      '翻译时不必写出仓位管理。',
    );
    buffer.writeln(
      '- 用户没有提到卖出条件时,sell 为空数组(空数组表示一直持有)。',
    );
    buffer.writeln(
      '- 只输出一个合法的 JSON 对象(可放在 ```json 代码块中),不要输出任何'
      '解释、注释或 JSON 之外的内容。',
    );
    return buffer.toString();
  }

  /// Translates [strategyText] for a stock into rules. Never throws.
  Future<TranslatedStrategy> translate({
    required LlmProviderConfig provider,
    required String apiKey,
    required String name,
    required String code,
    required String strategyText,
    required int years,
  }) async {
    final result = await _client.chatCompletion(
      provider: provider,
      apiKey: apiKey,
      systemPrompt: buildSystemPrompt(),
      userPrompt: buildUserPrompt(
        name: name,
        code: code,
        strategyText: strategyText,
        years: years,
      ),
      temperature: 0.2,
    );
    final failure = result.errorDescription;
    if (failure != null) {
      return TranslatedStrategy(error: 'AI 翻译失败:$failure');
    }
    final content = result.content;
    if (content == null || content.trim().isEmpty) {
      return const TranslatedStrategy(error: 'AI 未返回任何内容');
    }
    final jsonMap = OpenAiCompatibleClient.extractJsonObject(content);
    final strategy = BacktestStrategy.parse(jsonMap);
    if (strategy == null) {
      return const TranslatedStrategy(
        error: 'AI 未能生成可回测的规则,请换一种描述,或直接选择下方预设策略',
      );
    }
    return TranslatedStrategy(strategy: strategy);
  }
}
