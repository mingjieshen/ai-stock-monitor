import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/sim_trading/domain/sim_engine.dart';

void main() {
  test('fees match the A-share model', () {
    // 万2.5 commission with ¥5 minimum; stamp duty 万5 on sells only.
    expect(SimEngine.buyFee(10000), 5.0); // min commission applies
    expect(SimEngine.buyFee(100000), closeTo(25, 1e-9));
    expect(SimEngine.sellFee(10000), closeTo(5 + 5, 1e-9));
    expect(SimEngine.sellFee(100000), closeTo(25 + 50, 1e-9));
  });

  test('tryBuy validates lots, price and cash', () {
    final ok = SimEngine.tryBuy(cash: 100000, price: 10, quantity: 1000);
    expect(ok.isValid, isTrue);
    expect(ok.amount, 10000);
    expect(ok.fee, 5.0);
    expect(ok.cashAfter, closeTo(89995, 1e-9));

    expect(
      SimEngine.tryBuy(cash: 100000, price: 10, quantity: 150).failure,
      contains('100 股'),
    );
    expect(
      SimEngine.tryBuy(cash: 100000, price: 0, quantity: 100).failure,
      contains('价格'),
    );
    expect(
      SimEngine.tryBuy(cash: 1000, price: 10, quantity: 100).failure,
      contains('资金不足'),
    );
  });

  test('trySell enforces T+1 sellable quantity', () {
    final ok = SimEngine.trySell(price: 10, quantity: 500, sellableQty: 500);
    expect(ok.isValid, isTrue);
    expect(ok.amount, 5000);
    expect(ok.fee, closeTo(5 + 2.5, 1e-9));

    expect(
      SimEngine.trySell(price: 10, quantity: 600, sellableQty: 500).failure,
      contains('T+1'),
    );
    expect(
      SimEngine.trySell(price: 10, quantity: 0, sellableQty: 500).failure,
      isNotNull,
    );
  });

  test('refreshSellable unlocks shares bought on earlier days only', () {
    const positions = <SimPosition>[
      SimPosition(
        fullSymbol: 'sh600519',
        name: '贵州茅台',
        quantity: 500,
        sellableQty: 0,
        avgCost: 1500,
        lastBuyDate: '2026-12-17',
      ),
      SimPosition(
        fullSymbol: 'sz300750',
        name: '宁德时代',
        quantity: 200,
        sellableQty: 100,
        avgCost: 250,
        lastBuyDate: '2026-12-18',
      ),
    ];
    final refreshed = SimEngine.refreshSellable(positions, '2026-12-18');
    expect(refreshed[0].sellableQty, 500); // yesterday → unlocked
    expect(refreshed[1].sellableQty, 100); // today → still locked
  });

  test('afterBuy keeps new shares locked and updates avg cost', () {
    const position = SimPosition(
      fullSymbol: 'sh600519',
      name: '贵州茅台',
      quantity: 500,
      sellableQty: 500,
      avgCost: 1500,
      lastBuyDate: '2026-12-17',
    );
    final updated = position.afterBuy(
      addedQty: 100,
      amount: 151000,
      fee: 37.75,
      today: '2026-12-18',
    );
    expect(updated.quantity, 600);
    expect(updated.sellableQty, 500); // unchanged: new shares are T+1
    expect(updated.lastBuyDate, '2026-12-18');
    expect(updated.avgCost, closeTo((500 * 1500 + 151000 + 37.75) / 600, 1e-9));
  });

  test('afterSell reduces quantity and deletes closed positions', () {
    const position = SimPosition(
      fullSymbol: 'sh600519',
      name: '贵州茅台',
      quantity: 500,
      sellableQty: 400,
      avgCost: 1500,
      lastBuyDate: '2026-12-17',
    );
    final partial = position.afterSell(200);
    expect(partial, isNotNull);
    expect(partial!.quantity, 300);
    expect(partial.sellableQty, 200);
    expect(position.afterSell(500), isNull);
  });

  test('rankLabel maps returns to 段位', () {
    expect(SimEngine.rankLabel(-40), '韭菜新芽');
    expect(SimEngine.rankLabel(-30), '稳健学徒');
    expect(SimEngine.rankLabel(-5), '进阶猎手');
    expect(SimEngine.rankLabel(10), '短线游资');
    expect(SimEngine.rankLabel(30), '私募新贵');
    expect(SimEngine.rankLabel(60), '股市传奇');
    expect(SimEngine.rankLabel(100), '东方股神');
  });

  test('formatDate pads month and day', () {
    expect(SimEngine.formatDate(DateTime(2026, 1, 5)), '2026-01-05');
  });
}
