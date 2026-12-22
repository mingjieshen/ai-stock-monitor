import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';
import 'package:ai_stock_monitor/features/stock_analysis/data/stock_analysis_service.dart';
import 'package:ai_stock_monitor/features/stock_analysis/data/stock_news_search_client.dart';
import 'package:ai_stock_monitor/features/stock_analysis/domain/stock_deep_analysis.dart';

void main() {
  final holding = Holding(
    fullSymbol: 'sh600519',
    code: '600519',
    name: '贵州茅台',
    shares: 100,
    costPrice: 1400,
    createdAt: DateTime(2026, 12, 1),
  );
  final quote = StockQuote(
    fullSymbol: 'sh600519',
    code: '600519',
    name: '贵州茅台',
    currentPrice: 1516.44,
    prevClose: 1486.40,
    openPrice: 1490.0,
    highPrice: 1522.0,
    lowPrice: 1486.6,
    changePercent: 2.02,
    updatedAt: DateTime(2026, 12, 18, 16, 14),
    volume: 33470,
    amount: 504443,
    turnoverRate: 0.27,
    peTtm: 23.07,
    amplitude: 2.38,
    marketCap: 18956.74,
    limitUpPrice: 1635.04,
    limitDownPrice: 1337.76,
    volumeRatio: 1.01,
  );
  final bars = <KlineBar>[
    for (var i = 1; i <= 30; i++)
      KlineBar(
        date: DateTime(2026, 11, i),
        open: 1500 - i.toDouble(),
        close: 1510 - i.toDouble(),
        high: 1520 - i.toDouble(),
        low: 1490 - i.toDouble(),
        volume: 30000,
      ),
  ];
  final news = <StockNewsItem>[
    const StockNewsItem(
      title: '贵州茅台拟发放320亿元现金红利',
      date: '2026-12-18 06:43:13',
      content: '公司实施2026年中期权益分派,每股派发现金红利25.6元。',
      mediaName: '证券时报',
      url: 'https://example.com/a',
    ),
  ];

  group('StockAnalysisService.buildFactorPrompt', () {
    test('includes quote fields, kline summary and news', () {
      final prompt = StockAnalysisService.buildFactorPrompt(
        holding: holding,
        quote: quote,
        bars: bars,
        news: news,
      );
      expect(prompt, contains('贵州茅台'));
      expect(prompt, contains('600519'));
      expect(prompt, contains('1516.44'));
      expect(prompt, contains('市盈率TTM 23.07'));
      expect(prompt, contains('涨停价 1635.04'));
      expect(prompt, contains('近 30 日 K 线摘要'));
      expect(prompt, contains('MA5'));
      expect(prompt, contains('贵州茅台拟发放320亿元现金红利'));
      expect(prompt, contains('factors'));
    });

    test('degrades when quote and news are missing', () {
      final prompt = StockAnalysisService.buildFactorPrompt(
        holding: holding,
        quote: null,
        bars: const <KlineBar>[],
        news: const <StockNewsItem>[],
      );
      expect(prompt, contains('行情:暂无'));
      expect(prompt, contains('暂无数据'));
      expect(prompt, contains('(暂无)'));
    });
  });

  group('StockAnalysisService.parseFactors', () {
    test('parses factors inside code fences and sorts inputs', () {
      final factors = StockAnalysisService.parseFactors('''
```json
{
  "factors": [
    {"name": "政策补贴退坡", "category": "政策面", "importance": 5, "description": "影响毛利率"},
    {"name": "估值偏高", "category": "基本面", "importance": "3", "description": "PE处于高位"}
  ]
}
```
''');
      expect(factors, hasLength(2));
      expect(factors.first.category, FactorCategory.policy);
      expect(factors.first.importance, 5);
      expect(factors.last.importance, 3);
    });

    test('clamps importance and dedupes names', () {
      final factors = StockAnalysisService.parseFactors('''
{"factors": [
  {"name": "A", "category": "其他", "importance": 99, "description": ""},
  {"name": "A", "category": "资金面", "importance": 2, "description": ""}
]}
''');
      expect(factors, hasLength(1));
      expect(factors.single.importance, 5);
      expect(factors.single.category, FactorCategory.other);
    });

    test('returns empty for garbage', () {
      expect(StockAnalysisService.parseFactors('没有任何 JSON'), isEmpty);
      expect(StockAnalysisService.parseFactors(''), isEmpty);
    });
  });

  group('StockAnalysisService.buildDeepAnalysisPrompt', () {
    test('lists factors with per-factor news and forbids fabrication', () {
      final factors = StockAnalysisService.parseFactors(
        '{"factors": [{"name": "分红政策", "category": "消息面", "importance": 4, "description": "高分红"}]}',
      );
      final prompt = StockAnalysisService.buildDeepAnalysisPrompt(
        holding: holding,
        quote: quote,
        bars: bars,
        factors: factors,
        factorNews: <String, List<StockNewsItem>>{
          '分红政策': news,
        },
      );
      expect(prompt, contains('分红政策'));
      expect(prompt, contains('重要性 4/5'));
      expect(prompt, contains('贵州茅台拟发放320亿元现金红利'));
      expect(prompt, contains('禁止编造'));
      expect(prompt, contains('factorAnalyses'));
    });
  });

  group('StockAnalysisService.parseDeepAnalysis', () {
    test('parses a complete phase-2 report', () {
      final factors = StockAnalysisService.parseFactors(
        '{"factors": [{"name": "分红政策", "category": "消息面", "importance": 4, "description": ""}]}',
      );
      final report = StockAnalysisService.parseDeepAnalysis(
        '''
```json
{
  "factorAnalyses": [
    {"factor": "分红政策", "direction": "利好", "evidence": ["贵州茅台拟发放320亿元现金红利"], "analysis": "高分红提升股东回报,对股价构成支撑。"}
  ],
  "conclusion": "基本面稳健,估值合理,中期偏多。",
  "riskScore": 35,
  "riskLevel": "中等偏低",
  "actionAdvice": "继续持有"
}
```
''',
        symbol: holding.fullSymbol,
        name: holding.name,
        factors: factors,
        modelUsed: 'deepseek-chat',
        skillName: '价值投资基本面分析',
      );
      expect(report.factorAnalyses, hasLength(1));
      expect(report.factorAnalyses.single.direction, '利好');
      expect(report.factorAnalyses.single.evidence, hasLength(1));
      expect(report.conclusion, contains('稳健'));
      expect(report.riskScore, 35);
      expect(report.riskLevel, '中等偏低');
      expect(report.actionAdvice, '继续持有');
      expect(report.skillName, '价值投资基本面分析');
    });

    test('clamps riskScore and degrades gracefully without JSON', () {
      final degraded = StockAnalysisService.parseDeepAnalysis(
        '没有 JSON 的输出',
        symbol: 'sh600519',
        name: '贵州茅台',
        factors: const <StockFactor>[],
        modelUsed: 'qwen-plus',
        skillName: '',
      );
      expect(degraded.riskScore, -1);
      expect(degraded.riskLevel, '未知');
      expect(degraded.rawContent, '没有 JSON 的输出');

      final clamped = StockAnalysisService.parseDeepAnalysis(
        '{"riskScore": 250, "conclusion": "x"}',
        symbol: 'sh600519',
        name: '贵州茅台',
        factors: const <StockFactor>[],
        modelUsed: 'qwen-plus',
        skillName: '',
      );
      expect(clamped.riskScore, 100);
      expect(clamped.riskLevel, '未知');
    });
  });

  group('StockAnalysisService.describeKlineSeries', () {
    test('describes closes, range and moving averages', () {
      final text = StockAnalysisService.describeKlineSeries(bars);
      expect(text, contains('近 30 日 K 线摘要'));
      expect(text, contains('区间最高'));
      expect(text, contains('MA20'));
      expect(text, contains('% 位置'));
    });

    test('handles empty series', () {
      expect(
        StockAnalysisService.describeKlineSeries(const <KlineBar>[]),
        contains('暂无数据'),
      );
    });
  });

  group('StockNewsSearchClient.extractNewsItems', () {
    test('parses JSONP response with news list', () {
      final items = StockNewsSearchClient.extractNewsItems('''
callback({"code":0,"msg":"OK","hitsTotal":1,"result":{"cmsArticleWebOld":[
  {"date":"2026-12-18 06:43:13","code":"x","title":"贵州茅台拟发放红利","content":"每股25.6元","mediaName":"证券时报","url":"https://e.com/a"}
]}})
''');
      expect(items, hasLength(1));
      expect(items.single.title, '贵州茅台拟发放红利');
      expect(items.single.mediaName, '证券时报');
      expect(items.single.toPromptLine(), contains('证券时报'));
    });

    test('returns empty for error payloads and garbage', () {
      expect(
        StockNewsSearchClient.extractNewsItems(
          'callback({"code":1,"msg":"error"})',
        ),
        isEmpty,
      );
      expect(StockNewsSearchClient.extractNewsItems(null), isEmpty);
      expect(StockNewsSearchClient.extractNewsItems('not json'), isEmpty);
    });
  });
}
