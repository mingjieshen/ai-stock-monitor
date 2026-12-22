import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:ai_stock_monitor/features/monitor/data/monitor_config_repository.dart';
import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/monitor/presentation/monitor_config_provider.dart';
import 'package:ai_stock_monitor/features/portfolio/data/tencent_quote_client.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';
import 'package:ai_stock_monitor/features/portfolio/presentation/portfolio_screen.dart';

/// Quote feed that counts fetch calls and returns a fixed price.
class _FakeQuoteClient extends TencentQuoteClient {
  int calls = 0;
  double price = 1.00;

  @override
  Future<Map<String, StockQuote>> fetchBatchQuotes(List<String> symbols) async {
    calls++;
    return <String, StockQuote>{
      for (final symbol in symbols) symbol: _quote(symbol),
    };
  }

  StockQuote _quote(String symbol) {
    final code = symbol.length > 2 ? symbol.substring(2) : symbol;
    return StockQuote(
      fullSymbol: symbol,
      code: code,
      name: '测试股票',
      currentPrice: price,
      prevClose: 1.00,
      openPrice: 1.00,
      highPrice: price,
      lowPrice: price,
      changePercent: (price - 1.00) * 100,
      updatedAt: DateTime(2026, 12, 18, 10, 30),
    );
  }
}

/// Fixed holding list so the test never touches a database (DB futures hang
/// inside `testWidgets`' FakeAsync zone).
class _FakeHoldingsNotifier extends HoldingsNotifier {
  @override
  Future<List<Holding>> build() async => <Holding>[
        Holding(
          fullSymbol: 'sh515400',
          code: '515400',
          name: '大数据ETF',
          shares: 100,
          costPrice: 1.0,
          createdAt: DateTime(2026, 12, 18, 9, 30),
        ),
      ];
}

class _FakeMonitorConfigRepository extends MonitorConfigRepository {
  _FakeMonitorConfigRepository(this.config);

  MonitorConfig config;

  @override
  Future<MonitorConfig> loadConfig() async => config;

  @override
  Future<void> saveConfig(MonitorConfig config) async {
    this.config = config;
  }
}

void main() {
  testWidgets(
      'auto-refreshes quotes at the configured polling interval while '
      'visible, without manual pulls', (tester) async {
    final client = _FakeQuoteClient();
    final configRepo = _FakeMonitorConfigRepository(
      const MonitorConfig(intervalMinutes: 5, onlyTradingHours: false),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          holdingsProvider.overrideWith(_FakeHoldingsNotifier.new),
          quoteClientProvider.overrideWithValue(client),
          monitorConfigRepositoryProvider.overrideWithValue(configRepo),
        ],
        child: const MaterialApp(home: PortfolioScreen()),
      ),
    );
    // Initial load: holdings resolve, quotes fetch once.
    await tester.pump();
    expect(client.calls, 1);

    // Five one-minute ticks → the first auto refresh at the 5-minute mark.
    await tester.pump(const Duration(minutes: 5));
    await tester.pump();
    expect(client.calls, 2);

    // Four more minutes → still inside the current 5-minute window.
    await tester.pump(const Duration(minutes: 4));
    await tester.pump();
    expect(client.calls, 2);

    // The tenth tick → the second auto refresh.
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(client.calls, 3);

    // The status line shows the real configured interval.
    expect(find.textContaining('每5分'), findsOneWidget);

    // Unmount so the periodic ticker is cancelled before the test ends.
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
