import 'quote.dart';

/// A single position held by the user.
class Holding {
  const Holding({
    required this.fullSymbol,
    required this.code,
    required this.name,
    required this.shares,
    this.costPrice,
    required this.createdAt,
  });

  /// Market-prefixed symbol, e.g. `sh518880`.
  final String fullSymbol;

  /// Bare 6-digit code, e.g. `518880`.
  final String code;

  /// Security display name, e.g. `黄金ETF华安`.
  final String name;

  /// Number of shares held.
  final int shares;

  /// Average cost price per share. `null` or non-positive means unknown.
  final double? costPrice;

  /// When the holding was first added.
  final DateTime createdAt;

  bool get _hasValidCostPrice {
    final cost = costPrice;
    return cost != null && cost.isFinite && cost > 0;
  }

  /// Current market value at [q]'s latest price.
  double marketValue(StockQuote q) => q.currentPrice * shares;

  /// Today's profit/loss based on the previous close in [q].
  double todayPnl(StockQuote q) => (q.currentPrice - q.prevClose) * shares;

  /// Cumulative profit/loss against [costPrice].
  ///
  /// Returns `0` when [costPrice] is `null` or not positive.
  double totalPnl(StockQuote q) {
    if (!_hasValidCostPrice) {
      return 0;
    }
    final pnl = (q.currentPrice - costPrice!) * shares;
    return pnl.isFinite ? pnl : 0;
  }

  /// Cumulative profit/loss percentage against [costPrice].
  ///
  /// Returns `0` when [costPrice] is `null` or not positive, and never
  /// produces `NaN` or `Infinity`.
  double totalPnlPct(StockQuote q) {
    if (!_hasValidCostPrice) {
      return 0;
    }
    final pct = (q.currentPrice - costPrice!) / costPrice! * 100;
    return pct.isFinite ? pct : 0;
  }

  /// Returns a copy with the given fields replaced.
  Holding copyWith({
    String? fullSymbol,
    String? code,
    String? name,
    int? shares,
    double? costPrice,
    bool clearCostPrice = false,
    DateTime? createdAt,
  }) {
    return Holding(
      fullSymbol: fullSymbol ?? this.fullSymbol,
      code: code ?? this.code,
      name: name ?? this.name,
      shares: shares ?? this.shares,
      costPrice: clearCostPrice ? null : (costPrice ?? this.costPrice),
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
