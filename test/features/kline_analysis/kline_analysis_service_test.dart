import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/kline_analysis/data/kline_analysis_service.dart';
import 'package:ai_stock_monitor/features/kline_analysis/domain/kline_pattern_analyzer.dart';

void main() {
  const result = KlineAnalysisResult(
    findings: <KlineFinding>[
      KlineFinding(
        category: FindingCategory.comboPattern,
        name: '看涨吞没',
        direction: FindingDirection.bullish,
        meaning: '阳线实体完全吞没前一根阴线实体',
        plainTalk: '买方重新夺回控制权。',
      ),
    ],
    ma5: 10.2,
    ma10: 10.1,
    ma20: 9.8,
    ma60: 9.5,
    support20d: 9.4,
    resistance20d: 11.0,
    volumeRatio: 1.8,
    aboveMa20: true,
  );

  test('buildAiPrompt embeds the local facts and forbids fabrication', () {
    final prompt = KlineAnalysisService.buildAiPrompt(
      name: '贵州茅台',
      code: '600519',
      result: result,
      todayLine: '今天收出一根阳线,涨跌幅 +1.20%。',
    );
    expect(prompt, contains('贵州茅台(600519)'));
    expect(prompt, contains('今天收出一根阳线'));
    expect(prompt, contains('看涨吞没'));
    expect(prompt, contains('不要编造'));
    expect(prompt, contains('MA20=9.80'));
    expect(prompt, contains('压力位 11.00'));
    expect(prompt, contains('350 字'));
  });

  test('buildAiPrompt handles empty findings', () {
    final prompt = KlineAnalysisService.buildAiPrompt(
      name: 'x',
      code: '000001',
      result: const KlineAnalysisResult(),
      todayLine: 'line',
    );
    expect(prompt, contains('未识别到明显的经典形态'));
  });

  test('buildLocalSummary explains findings and includes beginner tips', () {
    final summary = KlineAnalysisService.buildLocalSummary(
      result: result,
      todayLine: '今天收出一根阳线。',
    );
    expect(summary, contains('今天收出一根阳线'));
    expect(summary, contains('看涨吞没'));
    expect(summary, contains('买方重新夺回控制权'));
    expect(summary, contains('新手提示'));
    expect(summary, contains('止损'));
  });

  test('buildLocalSummary handles no findings gracefully', () {
    final summary = KlineAnalysisService.buildLocalSummary(
      result: const KlineAnalysisResult(),
      todayLine: '今天收出一根阴线。',
    );
    expect(summary, contains('多看少动'));
  });
}
