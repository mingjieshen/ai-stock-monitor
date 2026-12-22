import 'dart:math' as math;

/// Pure trading logic for the paper-trading account (模拟盘).
///
/// A-share rules applied: buys must be multiples of 100 shares, T+1 (shares
/// bought today cannot be sold until the next trading day), commission 万2.5
/// (min ¥5) on both sides plus stamp duty 万5 on sells.
class SimEngine {
  const SimEngine._();

  static const double commissionRate = 0.00025;
  static const double minCommission = 5.0;
  static const double stampTaxRate = 0.0005;

  static const double defaultInitialCash = 1000000;

  /// Commission for an order of [amount] 元.
  static double buyFee(double amount) =>
      math.max(amount * commissionRate, minCommission);

  /// Commission + stamp duty for a sell of [amount] 元.
  static double sellFee(double amount) =>
      math.max(amount * commissionRate, minCommission) +
      amount * stampTaxRate;

  /// Formats a date as `yyyy-MM-dd`.
  static String formatDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  /// Applies T+1: shares bought before [today] become sellable.
  ///
  /// Returns the updated positions (sellable quantities may change).
  static List<SimPosition> refreshSellable(
    List<SimPosition> positions,
    String today,
  ) {
    return <SimPosition>[
      for (final position in positions)
        position.lastBuyDate.compareTo(today) < 0
            ? position.copyWith(sellableQty: position.quantity)
            : position,
    ];
  }

  /// Validates and prices a buy. Returns `null` with [BuyResult.failure] when
  /// invalid (bad price, quantity not a multiple of 100, or insufficient
  /// cash).
  static BuyResult tryBuy({
    required double cash,
    required double price,
    required int quantity,
  }) {
    if (!price.isFinite || price <= 0) {
      return const BuyResult.failure('价格无效');
    }
    if (quantity < 100 || quantity % 100 != 0) {
      return const BuyResult.failure('买入数量必须是 100 股的整数倍');
    }
    final amount = quantity * price;
    final fee = buyFee(amount);
    if (amount + fee > cash + 1e-6) {
      return const BuyResult.failure('可用资金不足(含手续费)');
    }
    return BuyResult(
      quantity: quantity,
      amount: amount,
      fee: fee,
      cashAfter: cash - amount - fee,
    );
  }

  /// Validates and prices a sell. Returns `null` with [SellResult.failure]
  /// when invalid (bad price or more than the sellable quantity).
  static SellResult trySell({
    required double price,
    required int quantity,
    required int sellableQty,
  }) {
    if (!price.isFinite || price <= 0) {
      return const SellResult.failure('价格无效');
    }
    if (quantity <= 0) {
      return const SellResult.failure('卖出数量必须大于 0');
    }
    if (quantity > sellableQty) {
      return const SellResult.failure(
        '超过可卖数量(当日买入的股票 T+1 才能卖出)',
      );
    }
    final amount = quantity * price;
    final fee = sellFee(amount);
    return SellResult(
      quantity: quantity,
      amount: amount,
      fee: fee,
      cashAfter: 0, // Caller adds the existing cash.
    );
  }

  /// 段位 title derived from the total return percentage.
  static String rankLabel(double totalReturnPct) {
    if (totalReturnPct >= 100) {
      return '东方股神';
    }
    if (totalReturnPct >= 60) {
      return '股市传奇';
    }
    if (totalReturnPct >= 30) {
      return '私募新贵';
    }
    if (totalReturnPct >= 10) {
      return '短线游资';
    }
    if (totalReturnPct >= -10) {
      return '进阶猎手';
    }
    if (totalReturnPct >= -30) {
      return '稳健学徒';
    }
    return '韭菜新芽';
  }
}

/// Result of a validated buy.
class BuyResult {
  const BuyResult({
    required this.quantity,
    required this.amount,
    required this.fee,
    required this.cashAfter,
  }) : failure = null;

  const BuyResult.failure(String reason)
    : quantity = 0,
      amount = 0,
      fee = 0,
      cashAfter = 0,
      failure = reason;

  final int quantity;
  final double amount;
  final double fee;
  final double cashAfter;

  /// `null` when the buy is valid; otherwise a Chinese error message.
  final String? failure;

  bool get isValid => failure == null;
}

/// Result of a validated sell.
class SellResult {
  const SellResult({
    required this.quantity,
    required this.amount,
    required this.fee,
    this.cashAfter = 0,
  }) : failure = null;

  const SellResult.failure(String reason)
    : quantity = 0,
      amount = 0,
      fee = 0,
      cashAfter = 0,
      failure = reason;

  final int quantity;
  final double amount;
  final double fee;

  /// Caller adds the account's existing cash to this to get the new balance.
  final double cashAfter;

  final String? failure;

  bool get isValid => failure == null;
}

/// Paper-trading account (singleton row in the database).
class SimAccount {
  const SimAccount({
    required this.initialCash,
    required this.cash,
    required this.createdAt,
  });

  final double initialCash;
  final double cash;
  final DateTime createdAt;

  SimAccount copyWith({double? cash}) => SimAccount(
    initialCash: initialCash,
    cash: cash ?? this.cash,
    createdAt: createdAt,
  );
}

/// One paper-trading position.
class SimPosition {
  const SimPosition({
    required this.fullSymbol,
    required this.name,
    required this.quantity,
    required this.sellableQty,
    required this.avgCost,
    required this.lastBuyDate,
  });

  final String fullSymbol;
  final String name;
  final int quantity;

  /// Quantity available to sell today (T+1 constrained).
  final int sellableQty;

  /// Average cost per share including buy fees.
  final double avgCost;

  /// Date (`yyyy-MM-dd`) of the last buy.
  final String lastBuyDate;

  SimPosition copyWith({int? sellableQty, int? quantity}) => SimPosition(
    fullSymbol: fullSymbol,
    name: name,
    quantity: quantity ?? this.quantity,
    sellableQty: sellableQty ?? this.sellableQty,
    avgCost: avgCost,
    lastBuyDate: lastBuyDate,
  );

  /// Position after buying [addedQty] shares at [amount]+[fee] total cost.
  SimPosition afterBuy({
    required int addedQty,
    required double amount,
    required double fee,
    required String today,
  }) {
    final newQuantity = quantity + addedQty;
    final newAvgCost = (avgCost * quantity + amount + fee) / newQuantity;
    return SimPosition(
      fullSymbol: fullSymbol,
      name: name,
      quantity: newQuantity,
      // New shares are T+1 locked, so today's sellable quantity does not
      // change.
      sellableQty: sellableQty,
      avgCost: newAvgCost,
      lastBuyDate: today,
    );
  }

  /// Position after selling [soldQty] shares, or `null` when fully closed.
  SimPosition? afterSell(int soldQty) {
    final remaining = quantity - soldQty;
    if (remaining <= 0) {
      return null;
    }
    return SimPosition(
      fullSymbol: fullSymbol,
      name: name,
      quantity: remaining,
      sellableQty: sellableQty - soldQty,
      avgCost: avgCost,
      lastBuyDate: lastBuyDate,
    );
  }
}

/// One executed paper trade.
class SimTrade {
  const SimTrade({
    this.id,
    required this.fullSymbol,
    required this.name,
    required this.isBuy,
    required this.price,
    required this.quantity,
    required this.amount,
    required this.fee,
    required this.tradedAt,
  });

  final int? id;
  final String fullSymbol;
  final String name;
  final bool isBuy;
  final double price;
  final int quantity;
  final double amount;
  final double fee;
  final DateTime tradedAt;
}

/// One daily equity snapshot for the portfolio curve.
class SimSnapshot {
  const SimSnapshot({
    required this.date,
    required this.totalAsset,
    required this.cash,
    required this.positionValue,
  });

  final String date;
  final double totalAsset;
  final double cash;
  final double positionValue;
}
