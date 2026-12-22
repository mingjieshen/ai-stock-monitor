import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/stock_analysis/domain/stock_deep_analysis.dart';

void main() {
  StockDeepAnalysisReport buildReport() {
    const factors = <StockFactor>[
      StockFactor(
        name: '高分红政策',
        category: FactorCategory.policy,
        importance: 5,
        description: '影响股东回报',
      ),
      StockFactor(
        name: '估值偏高',
        category: FactorCategory.fundamental,
        importance: 3,
        description: '',
      ),
    ];
    return StockDeepAnalysisReport(
      symbol: 'sh600519',
      name: '贵州茅台',
      factors: factors,
      factorAnalyses: <FactorAnalysis>[
        FactorAnalysis(
          factor: factors.first,
          evidence: const <String>['贵州茅台拟发放320亿元现金红利'],
          analysis: '高分红提升股东回报。',
          direction: '利好',
        ),
      ],
      conclusion: '基本面稳健。',
      riskScore: 35,
      riskLevel: '中等偏低',
      actionAdvice: '继续持有',
      modelUsed: 'deepseek-chat',
      skillName: '价值投资基本面分析',
      generatedAt: DateTime(2026, 12, 18, 16, 30),
    );
  }

  test('encode/decode round-trips the full report', () {
    final report = buildReport();
    final json = encodeStockAnalysisReport(report);
    final decoded = decodeStockAnalysisReport(
      json,
      symbol: 'sh600519',
      name: '贵州茅台',
    );
    expect(decoded, isNotNull);
    expect(decoded!.factors, hasLength(2));
    expect(decoded.factors.first.category, FactorCategory.policy);
    expect(decoded.factors.first.importance, 5);
    expect(decoded.factorAnalyses, hasLength(1));
    expect(decoded.factorAnalyses.single.direction, '利好');
    expect(decoded.factorAnalyses.single.evidence, hasLength(1));
    expect(decoded.conclusion, '基本面稳健。');
    expect(decoded.riskScore, 35);
    expect(decoded.riskLevel, '中等偏低');
    expect(decoded.actionAdvice, '继续持有');
    expect(decoded.skillName, '价值投资基本面分析');
    expect(decoded.generatedAt, DateTime(2026, 12, 18, 16, 30));
  });

  test('decode tolerates missing fields', () {
    final decoded = decodeStockAnalysisReport(
      '{"conclusion": "x", "riskScore": 999}',
      symbol: 'sh600519',
      name: '贵州茅台',
    );
    expect(decoded, isNotNull);
    expect(decoded!.factors, isEmpty);
    expect(decoded.factorAnalyses, isEmpty);
    expect(decoded.riskScore, 100, reason: '越界钳制到 100');
    expect(decoded.riskLevel, '');
  });

  test('decode returns null on garbage', () {
    expect(
      decodeStockAnalysisReport('not json', symbol: 's', name: 'n'),
      isNull,
    );
  });
}
