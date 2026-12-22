import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/domain/llm_provider_config.dart';
import '../../portfolio/domain/holding.dart';
import '../../portfolio/domain/kline_bar.dart';
import '../../portfolio/domain/quote.dart';
import '../domain/stock_deep_analysis.dart';
import 'stock_news_search_client.dart';

/// Two-phase deep analysis engine for a single stock.
///
/// Phase 1 (`runFactorAnalysis`) lets the LLM enumerate the factors that may
/// move the stock (基本面/政策面/资金面/...). Phase 2 (`runDeepAnalysis`)
/// feeds per-factor news/policy evidence back to the LLM together with the
/// factor list, the K-line series and the active analysis skill methodology,
/// and returns a structured [StockDeepAnalysisReport].
///
/// All methods never throw; failures yield empty factors / a degraded report.
class StockAnalysisService {
  StockAnalysisService({OpenAiCompatibleClient? client})
    : _client = client ?? OpenAiCompatibleClient();

  final OpenAiCompatibleClient _client;

  /// Phase 1: identify the factors influencing [holding] and return them
  /// ordered by importance (highest first). Empty on failure.
  Future<List<StockFactor>> runFactorAnalysis({
    required LlmProviderConfig provider,
    required String apiKey,
    required String framework,
    required Holding holding,
    required StockQuote? quote,
    required List<KlineBar> bars,
    required List<StockNewsItem> news,
  }) async {
    final prompt = buildFactorPrompt(
      holding: holding,
      quote: quote,
      bars: bars,
      news: news,
    );
    final result = await _client.chatCompletion(
      provider: provider,
      apiKey: apiKey,
      systemPrompt: framework,
      userPrompt: prompt,
      temperature: 0.5,
    );
    final content = result.content;
    if (content == null || content.trim().isEmpty) {
      return const <StockFactor>[];
    }
    final factors = parseFactors(content);
    factors.sort((a, b) => b.importance.compareTo(a.importance));
    return factors;
  }

  /// Phase 2: deep analysis per factor with news/policy evidence.
  Future<StockDeepAnalysisReport> runDeepAnalysis({
    required LlmProviderConfig provider,
    required String apiKey,
    required String framework,
    required Holding holding,
    required StockQuote? quote,
    required List<KlineBar> bars,
    required List<StockFactor> factors,
    required Map<String, List<StockNewsItem>> factorNews,
    required String skillName,
  }) async {
    final prompt = buildDeepAnalysisPrompt(
      holding: holding,
      quote: quote,
      bars: bars,
      factors: factors,
      factorNews: factorNews,
    );
    final result = await _client.chatCompletion(
      provider: provider,
      apiKey: apiKey,
      systemPrompt: framework,
      userPrompt: prompt,
      temperature: 0.7,
    );
    return parseDeepAnalysis(
      result.content,
      symbol: holding.fullSymbol,
      name: holding.name,
      factors: factors,
      modelUsed: provider.modelName,
      skillName: skillName,
    );
  }

  /// Builds the phase-1 factor identification prompt. Pure and deterministic.
  static String buildFactorPrompt({
    required Holding holding,
    required StockQuote? quote,
    required List<KlineBar> bars,
    required List<StockNewsItem> news,
  }) {
    final buffer = StringBuffer();
    buffer.writeln(
      '你是资深 A 股研究员。请先为下面的个股梳理「当前最值得关注的影响因素」,'
      '为后续深度分析做准备。',
    );
    buffer.writeln();
    buffer.writeln('【个股信息】');
    buffer.writeln('${holding.name}(${holding.code}, ${holding.fullSymbol})');
    if (quote == null) {
      buffer.writeln('- 行情:暂无');
    } else {
      buffer.writeln('- 现价:${_money(quote.currentPrice)} 元,'
          '涨跌幅 ${_pct(quote.changePercent)},振幅 ${_pct(quote.amplitude)}');
      buffer.writeln('- 换手率 ${_pct(quote.turnoverRate)},'
          '量比 ${_num(quote.volumeRatio)}');
      buffer.writeln('- 市盈率TTM ${_num(quote.peTtm)},'
          '总市值 ${_num(quote.marketCap)} 亿元');
      buffer.writeln('- 涨停价 ${_money(quote.limitUpPrice)},'
          '跌停价 ${_money(quote.limitDownPrice)}');
    }
    buffer.writeln('- 持仓:${holding.shares} 股,'
        '${holding.costPrice == null ? '未填成本' : '成本价 ${_money(holding.costPrice!)} 元'}');
    buffer.writeln();
    buffer.writeln(describeKlineSeries(bars));
    buffer.writeln();
    buffer.writeln('【近期新闻与公告】');
    if (news.isEmpty) {
      buffer.writeln('(暂无)');
    } else {
      var index = 0;
      for (final item in news.take(12)) {
        index++;
        buffer.writeln('$index. ${item.toPromptLine()}');
      }
    }
    buffer.writeln();
    buffer.writeln('【任务】');
    buffer.writeln(
      '请从 基本面/技术面/消息面/政策面/资金面/情绪面/行业面/宏观面 等维度,'
      '梳理 5-8 个当前最值得关注的影响因素。每个因素需说明「为什么重要」。',
    );
    buffer.writeln('只输出一个 JSON 对象(可放在 ```json 代码块中),结构如下:');
    buffer.writeln('{');
    buffer.writeln('  "factors": [');
    buffer.writeln('    {');
    buffer.writeln('      "name": "因素名称(简短)",');
    buffer.writeln('      "category": "基本面/技术面/消息面/政策面/资金面/情绪面/行业面/宏观面 之一",');
    buffer.writeln('      "importance": 1 到 5 的整数(5=最重要),');
    buffer.writeln('      "description": "为什么重要,1-2 句话"');
    buffer.writeln('    }');
    buffer.writeln('  ]');
    buffer.writeln('}');
    buffer.writeln('不要输出 JSON 以外的内容。');
    return buffer.toString();
  }

  /// Builds the phase-2 deep analysis prompt. Pure and deterministic.
  static String buildDeepAnalysisPrompt({
    required Holding holding,
    required StockQuote? quote,
    required List<KlineBar> bars,
    required List<StockFactor> factors,
    required Map<String, List<StockNewsItem>> factorNews,
  }) {
    final buffer = StringBuffer();
    buffer.writeln(
      '你是资深 A 股研究员。下面针对单只个股做深度分析:先给出该股的影响因素'
      '清单,再针对每个因素给出检索到的相关新闻与政策,请逐因素深度分析,'
      '最后综合研判。',
    );
    buffer.writeln();
    buffer.writeln('【个股信息】');
    buffer.writeln('${holding.name}(${holding.code}, ${holding.fullSymbol})');
    if (quote == null) {
      buffer.writeln('- 行情:暂无');
    } else {
      buffer.writeln('- 现价:${_money(quote.currentPrice)} 元,'
          '涨跌幅 ${_pct(quote.changePercent)}');
      buffer.writeln('- 市盈率TTM ${_num(quote.peTtm)},'
          '总市值 ${_num(quote.marketCap)} 亿元,换手率 ${_pct(quote.turnoverRate)}');
    }
    buffer.writeln('- 持仓:${holding.shares} 股,'
        '${holding.costPrice == null ? '未填成本' : '成本价 ${_money(holding.costPrice!)} 元'}');
    buffer.writeln();
    buffer.writeln(describeKlineSeries(bars));
    buffer.writeln();
    buffer.writeln('【影响因素清单】');
    for (var i = 0; i < factors.length; i++) {
      final factor = factors[i];
      buffer.writeln(
        '${i + 1}. [${factor.category.label}] ${factor.name}'
        '(重要性 ${factor.importance}/5):${factor.description}',
      );
    }
    buffer.writeln();
    buffer.writeln('【各因素相关新闻与政策】');
    var hasNews = false;
    for (final factor in factors) {
      final items = factorNews[factor.name] ?? const <StockNewsItem>[];
      buffer.writeln('### ${factor.name}');
      if (items.isEmpty) {
        buffer.writeln('(未检索到直接相关新闻,请结合已知信息与常识谨慎分析,'
            '并明确说明信息不足)');
        continue;
      }
      hasNews = true;
      for (final item in items.take(5)) {
        buffer.writeln('- ${item.toPromptLine()}');
      }
    }
    if (!hasNews) {
      buffer.writeln('(整体未检索到新闻,分析时需注明信息不足,禁止编造新闻)');
    }
    buffer.writeln();
    buffer.writeln('【任务】');
    buffer.writeln(
      '1. 逐因素深度分析:每个因素给出「方向(利好/利空/中性)」「使用的证据'
      '(引用的新闻标题,最多3条)」「深度分析(150-300字,说明逻辑链与影响程度)」。',
    );
    buffer.writeln('2. 综合研判:结合所有因素与持仓成本、K线位置,给出结论、'
        '风险评级与操作建议。');
    buffer.writeln('只输出一个 JSON 对象(可放在 ```json 代码块中),结构如下:');
    buffer.writeln('{');
    buffer.writeln('  "factorAnalyses": [');
    buffer.writeln('    {');
    buffer.writeln('      "factor": "因素名称(与清单一致)",');
    buffer.writeln('      "direction": "利好/利空/中性 之一",');
    buffer.writeln('      "evidence": ["引用的新闻标题1", "标题2"],');
    buffer.writeln('      "analysis": "150-300 字的深度分析"');
    buffer.writeln('    }');
    buffer.writeln('  ],');
    buffer.writeln('  "conclusion": "综合结论(300 字以内)",');
    buffer.writeln('  "riskScore": 0 到 100 的整数(越高风险越大),');
    buffer.writeln('  "riskLevel": "低风险/中等偏低/中等/中等偏高/高风险 之一",');
    buffer.writeln('  "actionAdvice": "买入/加仓/继续持有/减仓/清仓/观望 之一 + 一句理由"');
    buffer.writeln('}');
    buffer.writeln(
      '要求:factorAnalyses 必须覆盖清单中的每一个因素;evidence 只能引用'
      '上面给出的新闻标题,禁止编造;不要输出 JSON 以外的内容。',
    );
    return buffer.toString();
  }

  /// Parses phase-1 model output into a factor list. Never throws.
  static List<StockFactor> parseFactors(String content) {
    final map = OpenAiCompatibleClient.extractJsonObject(content);
    if (map == null) {
      return const <StockFactor>[];
    }
    final raw = map['factors'];
    if (raw is! List) {
      return const <StockFactor>[];
    }
    final factors = <StockFactor>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final row = Map<String, dynamic>.from(item);
      final name = _displayString(row['name']);
      if (name.isEmpty || !seen.add(name)) {
        continue;
      }
      factors.add(
        StockFactor(
          name: name,
          category: FactorCategory.parse(row['category']),
          importance: _clampedImportance(row['importance']),
          description: _displayString(row['description']),
        ),
      );
    }
    return factors;
  }

  /// Parses phase-2 model output into a [StockDeepAnalysisReport].
  ///
  /// Degrades to a report with `riskScore == -1`, `riskLevel == '未知'` and
  /// the raw content retained; never throws.
  static StockDeepAnalysisReport parseDeepAnalysis(
    String? content, {
    required String symbol,
    required String name,
    required List<StockFactor> factors,
    required String modelUsed,
    required String skillName,
  }) {
    final generatedAt = DateTime.now();
    if (content == null || content.trim().isEmpty) {
      return StockDeepAnalysisReport(
        symbol: symbol,
        name: name,
        factors: factors,
        factorAnalyses: const <FactorAnalysis>[],
        conclusion: '大模型返回内容为空',
        riskScore: -1,
        riskLevel: '未知',
        actionAdvice: '',
        modelUsed: modelUsed,
        skillName: skillName,
        generatedAt: generatedAt,
        rawContent: content ?? '',
      );
    }
    final map = OpenAiCompatibleClient.extractJsonObject(content);
    if (map == null) {
      return StockDeepAnalysisReport(
        symbol: symbol,
        name: name,
        factors: factors,
        factorAnalyses: const <FactorAnalysis>[],
        conclusion: content,
        riskScore: -1,
        riskLevel: '未知',
        actionAdvice: '',
        modelUsed: modelUsed,
        skillName: skillName,
        generatedAt: generatedAt,
        rawContent: content,
      );
    }
    final riskLevel = _displayString(map['riskLevel']);
    return StockDeepAnalysisReport(
      symbol: symbol,
      name: name,
      factors: factors,
      factorAnalyses: _parseFactorAnalyses(map['factorAnalyses'], factors),
      conclusion: _displayString(map['conclusion']),
      riskScore: _clampedScore(map['riskScore']),
      riskLevel: riskLevel.isEmpty ? '未知' : riskLevel,
      actionAdvice: _displayString(map['actionAdvice']),
      modelUsed: modelUsed,
      skillName: skillName,
      generatedAt: generatedAt,
    );
  }

  /// Describes the K-line series compactly for AI prompts.
  static String describeKlineSeries(List<KlineBar> bars) {
    if (bars.isEmpty) {
      return '【近 120 日 K 线】暂无数据';
    }
    final closes = <double>[for (final bar in bars) bar.close];
    final recent = closes.length > 5 ? closes.sublist(closes.length - 5) : closes;
    var high = bars.first.high;
    var low = bars.first.low;
    for (final bar in bars) {
      if (bar.high > high) {
        high = bar.high;
      }
      if (bar.low < low) {
        low = bar.low;
      }
    }
    final ma5 = simpleMovingAverage(closes, 5, closes.length - 1);
    final ma10 = simpleMovingAverage(closes, 10, closes.length - 1);
    final ma20 = simpleMovingAverage(closes, 20, closes.length - 1);
    final ma60 = simpleMovingAverage(closes, 60, closes.length - 1);
    final last = bars.last;

    String ma(double? value) => value == null ? '数据不足' : _money(value);

    final buffer = StringBuffer();
    buffer.writeln('【近 ${bars.length} 日 K 线摘要】');
    buffer.writeln('- 最新收盘:${_money(last.close)} 元'
        '(近5日收盘:${recent.map(_money).join(', ')})');
    buffer.writeln('- 区间最高:${_money(high)} 元,区间最低:${_money(low)} 元');
    buffer.writeln('- MA5:${ma(ma5)},MA10:${ma(ma10)},'
        'MA20:${ma(ma20)},MA60:${ma(ma60)}');
    if (high > low) {
      final position = (last.close - low) / (high - low) * 100;
      buffer.writeln('- 最新价处于区间 ${position.toStringAsFixed(1)}% 位置');
    }
    return buffer.toString();
  }

  static List<FactorAnalysis> _parseFactorAnalyses(
    Object? raw,
    List<StockFactor> factors,
  ) {
    if (raw is! List) {
      return const <FactorAnalysis>[];
    }
    final byName = <String, StockFactor>{
      for (final factor in factors) factor.name: factor,
    };
    final analyses = <FactorAnalysis>[];
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final row = Map<String, dynamic>.from(item);
      final factorName = _displayString(row['factor']);
      final factor = byName[factorName] ??
          StockFactor(
            name: factorName.isEmpty ? '未知因素' : factorName,
            category: FactorCategory.other,
            importance: 3,
            description: '',
          );
      final evidence = <String>[];
      final evidenceRaw = row['evidence'];
      if (evidenceRaw is List) {
        for (final entry in evidenceRaw) {
          final text = _displayString(entry);
          if (text.isNotEmpty) {
            evidence.add(text);
          }
        }
      }
      final analysis = _displayString(row['analysis']);
      final direction = _displayString(row['direction']);
      if (analysis.isEmpty && evidence.isEmpty) {
        continue;
      }
      analyses.add(
        FactorAnalysis(
          factor: factor,
          evidence: evidence,
          analysis: analysis,
          direction: direction.isEmpty ? '中性' : direction,
        ),
      );
    }
    return analyses;
  }

  static int _clampedImportance(Object? raw) {
    final value = _toDouble(raw);
    if (value == null) {
      return 3;
    }
    final rounded = value.round();
    if (rounded < 1) {
      return 1;
    }
    if (rounded > 5) {
      return 5;
    }
    return rounded;
  }

  static int _clampedScore(Object? raw) {
    final value = _toDouble(raw);
    if (value == null) {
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

  static double? _toDouble(Object? raw) {
    if (raw is num) {
      final value = raw.toDouble();
      return value.isFinite ? value : null;
    }
    if (raw is String) {
      final value = double.tryParse(raw.trim());
      return value != null && value.isFinite ? value : null;
    }
    return null;
  }

  static String _displayString(Object? value) {
    if (value is String) {
      return value.trim();
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return '';
  }

  static String _money(double? value) {
    if (value == null || !value.isFinite) {
      return '--';
    }
    return value.toStringAsFixed(2);
  }

  static String _pct(double? value) {
    if (value == null || !value.isFinite) {
      return '--';
    }
    return '${value.toStringAsFixed(2)}%';
  }

  static String _num(double? value) {
    if (value == null || !value.isFinite) {
      return '--';
    }
    return value.toStringAsFixed(2);
  }
}
