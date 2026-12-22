import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/monitor/services/alert_insight_service.dart';

void main() {
  test('buildPrompt embeds the alert and news titles', () {
    final prompt = AlertInsightService.buildPrompt(
      name: '贵州茅台',
      code: '600519',
      alertMessage: '5分钟急速拉升 3.2%',
      newsTitles: <String>['标题一', '标题二'],
    );
    expect(prompt, contains('贵州茅台(600519)'));
    expect(prompt, contains('5分钟急速拉升 3.2%'));
    expect(prompt, contains('标题一'));
    expect(prompt, contains('标题二'));
    expect(prompt, contains('50字'));

    final emptyNews = AlertInsightService.buildPrompt(
      name: '贵州茅台',
      code: '600519',
      alertMessage: 'x',
      newsTitles: const <String>[],
    );
    expect(emptyNews, contains('（暂无）'));
  });

  test('cooldown gates repeated generations per stock', () {
    var now = DateTime(2026, 12, 19, 10, 0);
    final service = AlertInsightService(now: () => now);

    expect(service.isCoolingDown('600519'), isFalse);
    service.markGenerated('600519');
    expect(service.isCoolingDown('600519'), isTrue);
    // A different stock is unaffected.
    expect(service.isCoolingDown('300750'), isFalse);

    // Just before the hour elapses it is still cooling down…
    now = now.add(AlertInsightService.cooldown - const Duration(minutes: 1));
    expect(service.isCoolingDown('600519'), isTrue);
    // …and clears right after.
    now = now.add(const Duration(minutes: 2));
    expect(service.isCoolingDown('600519'), isFalse);
  });

  test('cleanContent strips fences, quotes and truncates', () {
    expect(AlertInsightService.cleanContent(null), isNull);
    expect(AlertInsightService.cleanContent('   '), isNull);
    expect(
      AlertInsightService.cleanContent('```\n"受政策消息刺激"\n```'),
      '受政策消息刺激',
    );
    expect(
      AlertInsightService.cleanContent('第一行\n第二行'),
      '第一行 第二行',
    );
    final long = List<String>.filled(30, '很长的原因分析').join();
    final cleaned = AlertInsightService.cleanContent(long)!;
    expect(cleaned.length, 121); // 120 chars + ellipsis
    expect(cleaned, endsWith('…'));
  });
}
