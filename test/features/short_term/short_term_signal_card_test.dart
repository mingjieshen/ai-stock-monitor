import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:ai_stock_monitor/features/short_term/domain/short_term_signal.dart';
import 'package:ai_stock_monitor/features/short_term/presentation/short_term_signal_card.dart';

void main() {
  testWidgets('renders signal, levels, hit rate and the risk disclaimer', (
    tester,
  ) async {
    const result = ShortTermSignalResult(
      type: ShortTermSignalType.trialEntry,
      close: 10.5,
      support: 9.8,
      resistance: 11.2,
      ma20: 10.3,
      hitRate: SignalHitRate(
        signalLabel: '短线试仓',
        occurrences: 12,
        wins: 7,
        winRatePct: 58.3,
        avgReturnPct: 0.42,
        barsScanned: 250,
        horizonDays: 1,
      ),
      barsCount: 250,
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ShortTermSignalCard(result: result)),
      ),
    );

    expect(find.text('短线试仓'), findsOneWidget);
    expect(find.text('支撑位'), findsOneWidget);
    expect(find.text('压力位'), findsOneWidget);
    expect(find.text('MA20'), findsOneWidget);
    expect(find.text('9.80'), findsOneWidget);
    expect(find.text('11.20'), findsOneWidget);
    expect(find.textContaining('58.3%'), findsOneWidget);
    expect(find.textContaining('+0.42%'), findsOneWidget);
    expect(find.textContaining('12'), findsWidgets);
    expect(find.textContaining('不构成投资建议'), findsOneWidget);
  });

  testWidgets('loading and unavailable cards render', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ShortTermSignalLoadingCard()),
      ),
    );
    expect(find.text('短线信号计算中…'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ShortTermSignalUnavailableCard()),
      ),
    );
    expect(find.text('K线数据不足，暂无法计算短线信号'), findsOneWidget);
  });
}
