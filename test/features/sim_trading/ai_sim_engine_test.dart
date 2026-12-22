import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/quote.dart';
import 'package:ai_stock_monitor/features/sim_trading/domain/ai_sim_engine.dart';
import 'package:ai_stock_monitor/features/sim_trading/domain/sim_engine.dart';

StockQuote quote({
  String fullSymbol = 'sh600036',
  String name = '招商银行',
  double price = 40.0,
  double changePercent = 1.0,
  double? volume = 100000,
  double? limitUpPrice,
  double? limitDownPrice,
}) {
  return StockQuote(
    fullSymbol: fullSymbol,
    code: fullSymbol.substring(2),
    name: name,
    currentPrice: price,
    prevClose: price,
    openPrice: price,
    highPrice: price,
    lowPrice: price,
    changePercent: changePercent,
    updatedAt: DateTime(2026, 12, 22, 10, 5),
    volume: volume,
    limitUpPrice: limitUpPrice,
    limitDownPrice: limitDownPrice,
  );
}

SimPosition position({
  String fullSymbol = 'sh600036',
  String name = '招商银行',
  int quantity = 300,
  int sellableQty = 300,
  double avgCost = 30.0,
  String lastBuyDate = '2026-12-21',
}) {
  return SimPosition(
    fullSymbol: fullSymbol,
    name: name,
    quantity: quantity,
    sellableQty: sellableQty,
    avgCost: avgCost,
    lastBuyDate: lastBuyDate,
  );
}

void main() {
  final now = DateTime(2026, 12, 22, 10, 30);

  group('parseDecision', () {
    test('parses buys/sells, aliases and symbol formats tolerantly', () {
      const content = '''
<think>先看银行板块</think>
```json
{
  "analysis": "银行护盘，小仓位试多",
  "actions": [
    {"side": "buy", "symbol": "600036.SH", "quantity": 200, "reason": "放量突破"},
    {"side": "卖出", "code": "sz000858", "quantity": "all", "reason": "止盈"},
    {"action": "hold", "symbol": "sh601318", "quantity": 100, "reason": "观望"},
    {"side": "buy", "symbol": "SH601318", "quantity": 0, "reason": "数量无效"},
    {"side": "sell", "symbol": "SH.600900"}
  ]
}
```
''';
      final decision = AiSimEngine.parseDecision(content);
      expect(decision, isNotNull);
      expect(decision!.analysis, '银行护盘，小仓位试多');
      expect(decision.actions.length, 3);

      final buy = decision.actions[0];
      expect(buy.isBuy, isTrue);
      expect(buy.fullSymbol, 'sh600036');
      expect(buy.quantity, 200);
      expect(buy.reason, '放量突破');

      final sellAll = decision.actions[1];
      expect(sellAll.isBuy, isFalse);
      expect(sellAll.fullSymbol, 'sz000858');
      expect(sellAll.sellAll, isTrue);

      // A sell without a quantity is treated as "close the position".
      final sellNoQty = decision.actions[2];
      expect(sellNoQty.isBuy, isFalse);
      expect(sellNoQty.fullSymbol, 'sh600900');
      expect(sellNoQty.sellAll, isTrue);
    });

    test('returns null when no JSON can be decoded', () {
      expect(AiSimEngine.parseDecision('我不知道该怎么操作'), isNull);
    });

    test('an empty actions list is a valid hold decision', () {
      final decision = AiSimEngine.parseDecision(
        '{"analysis":"大盘缩量震荡，先观望","actions":[]}',
      );
      expect(decision, isNotNull);
      expect(decision!.analysis, '大盘缩量震荡，先观望');
      expect(decision.actions, isEmpty);
    });
  });

  group('executeDecision', () {
    test('buy is clamped to 100-share lots and the 40% single-stock cap', () {
      final quotes = <String, StockQuote>{
        'sh600036': quote(price: 40),
      };
      final decision = AiSimDecision(
        analysis: '试多',
        actions: const <AiSimAction>[
          AiSimAction(
            isBuy: true,
            fullSymbol: 'sh600036',
            quantity: 5000,
            reason: '放量突破',
          ),
        ],
      );
      final result = AiSimEngine.executeDecision(
        cash: 100000,
        positions: const <SimPosition>[],
        quotes: quotes,
        decision: decision,
        now: now,
      );

      expect(result.steps.length, 1);
      final step = result.steps.single;
      // 40% of 100,000 = 40,000 → 1,000 shares at 40.
      expect(step.trade.quantity, 1000);
      expect(step.trade.amount, 40000);
      expect(step.trade.fee, 10); // 40,000 * 0.00025
      expect(step.cashAfter, closeTo(59990, 1e-6));
      expect(step.position, isNotNull);
      expect(step.position!.quantity, 1000);
      expect(step.position!.sellableQty, 0); // T+1 locked
      expect(step.position!.avgCost, closeTo(40.01, 1e-6));
      expect(result.cashAfter, closeTo(59990, 1e-6));
      expect(result.totalAssetAfter, closeTo(99990, 1e-6));
    });

    test('buy is skipped when cash cannot cover one board lot', () {
      final quotes = <String, StockQuote>{
        'sh600036': quote(price: 30),
        'sh601318': quote(fullSymbol: 'sh601318', name: '中国平安', price: 90),
      };
      final decision = AiSimDecision(
        analysis: '',
        actions: const <AiSimAction>[
          AiSimAction(
            isBuy: true,
            fullSymbol: 'sh600036',
            quantity: 100,
            reason: '便宜',
          ),
        ],
      );
      final result = AiSimEngine.executeDecision(
        cash: 1000,
        positions: <SimPosition>[
          position(
            fullSymbol: 'sh601318',
            name: '中国平安',
            quantity: 100,
            avgCost: 90,
          ),
        ],
        quotes: quotes,
        decision: decision,
        now: now,
      );

      expect(result.steps, isEmpty);
      expect(result.skipped.single, contains('可用资金不足'));
      expect(result.cashAfter, 1000);
    });

    test('rejects ST names, limit-up buys, missing quotes and a 6th position', () {
      final quotes = <String, StockQuote>{
        'sh600001': quote(fullSymbol: 'sh600001', name: '*ST风险', price: 5),
        'sh600036': quote(
          price: 44,
          limitUpPrice: 44,
        ),
        'sh600002': quote(fullSymbol: 'sh600002', name: '正常股票', price: 10),
      };
      final positions = <SimPosition>[
        for (var i = 0; i < 5; i++)
          position(
            fullSymbol: 'sz00000$i',
            name: '持仓$i',
            quantity: 100,
            avgCost: 10,
          ),
      ];
      final decision = AiSimDecision(
        analysis: '',
        actions: const <AiSimAction>[
          AiSimAction(isBuy: true, fullSymbol: 'sh600001', quantity: 100),
          AiSimAction(isBuy: true, fullSymbol: 'sh600036', quantity: 100),
          AiSimAction(isBuy: true, fullSymbol: 'sh600519', quantity: 100),
        ],
      );
      final result = AiSimEngine.executeDecision(
        cash: 5000,
        positions: const <SimPosition>[],
        quotes: quotes,
        decision: decision,
        now: now,
      );

      expect(result.steps, isEmpty);
      expect(result.skipped[0], contains('ST'));
      expect(result.skipped[1], contains('涨停'));
      expect(result.skipped[2], contains('暂无有效行情'));

      // 6th position is rejected when the 5 slots are already in use.
      final sixth = AiSimEngine.executeDecision(
        cash: 5000,
        positions: positions,
        quotes: quotes,
        decision: const AiSimDecision(
          analysis: '',
          actions: <AiSimAction>[
            AiSimAction(isBuy: true, fullSymbol: 'sh600002', quantity: 100),
          ],
        ),
        now: now,
      );
      expect(sixth.steps, isEmpty);
      expect(sixth.skipped.single, contains('持仓数量已达上限'));
    });

    test('sell enforces T+1, board lots and full close with fees', () {
      final quotes = <String, StockQuote>{
        'sh600036': quote(price: 40),
      };
      final locked = position(sellableQty: 0, lastBuyDate: '2026-12-22');
      final lockedResult = AiSimEngine.executeDecision(
        cash: 1000,
        positions: <SimPosition>[locked],
        quotes: quotes,
        decision: const AiSimDecision(
          analysis: '',
          actions: <AiSimAction>[
            AiSimAction(isBuy: false, fullSymbol: 'sh600036', quantity: 100),
          ],
        ),
        now: now,
      );
      expect(lockedResult.steps, isEmpty);
      expect(lockedResult.skipped.single, contains('T+1'));

      // Bought yesterday → sellable today. 150 is rounded down to 100, then
      // the second action closes the rest.
      final sellable = position(sellableQty: 300, lastBuyDate: '2026-12-21');
      final result = AiSimEngine.executeDecision(
        cash: 1000,
        positions: <SimPosition>[sellable],
        quotes: quotes,
        decision: const AiSimDecision(
          analysis: '',
          actions: <AiSimAction>[
            AiSimAction(isBuy: false, fullSymbol: 'sh600036', quantity: 150),
            AiSimAction(
              isBuy: false,
              fullSymbol: 'sh600036',
              sellAll: true,
              reason: '清仓',
            ),
          ],
        ),
        now: now,
      );

      expect(result.steps.length, 2);
      final first = result.steps[0];
      expect(first.trade.quantity, 100);
      expect(first.trade.amount, 4000);
      // max(4000*0.00025, 5) + 4000*0.0005 = 5 + 2 = 7.
      expect(first.trade.fee, 7);
      expect(first.position!.quantity, 200);
      expect(first.position!.sellableQty, 200);
      expect(first.cashAfter, closeTo(4993, 1e-6));

      final second = result.steps[1];
      expect(second.trade.quantity, 200);
      expect(second.trade.amount, 8000);
      // max(8000*0.00025, 5) + 8000*0.0005 = 5 + 4 = 9.
      expect(second.trade.fee, 9);
      expect(second.position, isNull);
      expect(second.cashAfter, closeTo(12984, 1e-6));
      expect(result.positionsAfter, isEmpty);
      expect(result.totalAssetAfter, closeTo(12984, 1e-6));
    });

    test('limit-down sells are rejected', () {
      final result = AiSimEngine.executeDecision(
        cash: 0,
        positions: <SimPosition>[position(sellableQty: 300)],
        quotes: <String, StockQuote>{
          'sh600036': quote(price: 36, limitDownPrice: 36),
        },
        decision: const AiSimDecision(
          analysis: '',
          actions: <AiSimAction>[
            AiSimAction(
              isBuy: false,
              fullSymbol: 'sh600036',
              sellAll: true,
            ),
          ],
        ),
        now: now,
      );
      expect(result.steps, isEmpty);
      expect(result.skipped.single, contains('跌停'));
    });

    test('caps executed actions per cycle', () {
      final quotes = <String, StockQuote>{
        for (var i = 0; i < 4; i++)
          'sz00000$i': quote(
            fullSymbol: 'sz00000$i',
            name: '股票$i',
            price: 10,
          ),
      };
      final actions = <AiSimAction>[
        for (var i = 0; i < 4; i++)
          AiSimAction(isBuy: true, fullSymbol: 'sz00000$i', quantity: 100),
      ];
      final result = AiSimEngine.executeDecision(
        cash: 100000,
        positions: const <SimPosition>[],
        quotes: quotes,
        decision: AiSimDecision(analysis: '', actions: actions),
        now: now,
      );
      expect(result.steps.length, AiSimEngine.maxActionsPerCycle);
      expect(result.skipped.single, contains('超过单轮最大操作数'));
    });
  });

  group('dailyStatFromBars', () {
    test('computes 5-day / 20-day change and MA20 from closes', () {
      final bars = <KlineBar>[
        for (var i = 1; i <= 25; i++)
          KlineBar(
            date: DateTime(2026, 11, 1).add(Duration(days: i)),
            open: i.toDouble(),
            close: i.toDouble(),
            high: i.toDouble(),
            low: i.toDouble(),
            volume: 1000,
          ),
      ];
      final stat = AiSimEngine.dailyStatFromBars(bars)!;
      expect(stat.chg5dPct, closeTo(25.0, 1e-9)); // 25 / 20 - 1
      expect(stat.chg20dPct, closeTo(400.0, 1e-9)); // 25 / 5 - 1
      expect(stat.ma20, closeTo(15.5, 1e-9)); // avg(6..25)
    });

    test('returns null for empty or invalid bars', () {
      expect(AiSimEngine.dailyStatFromBars(const <KlineBar>[]), isNull);
    });
  });

  group('computeTotalAsset', () {
    test('uses live price when available and falls back to average cost', () {
      final total = AiSimEngine.computeTotalAsset(
        cash: 1000,
        positions: <SimPosition>[
          position(quantity: 100, avgCost: 30),
          position(
            fullSymbol: 'sz000858',
            name: '五粮液',
            quantity: 100,
            avgCost: 120,
          ),
        ],
        quotes: <String, StockQuote>{
          'sh600036': quote(price: 40),
        },
      );
      expect(total, closeTo(1000 + 4000 + 12000, 1e-6));
    });
  });
}
