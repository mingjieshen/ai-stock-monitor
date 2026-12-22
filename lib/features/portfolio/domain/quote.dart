/// Real-time quote snapshot for a single A-share / ETF symbol.
class StockQuote {
  const StockQuote({
    required this.fullSymbol,
    required this.code,
    required this.name,
    required this.currentPrice,
    required this.prevClose,
    required this.openPrice,
    required this.highPrice,
    required this.lowPrice,
    required this.changePercent,
    required this.updatedAt,
    this.iopvPremiumRate,
    this.volume,
    this.amount,
    this.turnoverRate,
    this.peTtm,
    this.amplitude,
    this.marketCap,
    this.limitUpPrice,
    this.limitDownPrice,
    this.volumeRatio,
  });

  /// Market-prefixed symbol, e.g. `sh518880`.
  final String fullSymbol;

  /// Bare 6-digit code, e.g. `518880`.
  final String code;

  /// Security display name, e.g. `黄金ETF华安`.
  final String name;

  /// Latest price. Falls back to [prevClose] when the feed reports `0`.
  final double currentPrice;

  /// Previous close price.
  final double prevClose;

  /// Today's open price.
  final double openPrice;

  /// Intraday high price.
  final double highPrice;

  /// Intraday low price.
  final double lowPrice;

  /// Change percentage relative to [prevClose] (e.g. `0.57` means +0.57%).
  final double changePercent;

  /// IOPV premium/discount rate percentage for ETFs, `null` for non-ETFs.
  final double? iopvPremiumRate;

  /// Cumulative traded volume in lots (手), `null` when unknown.
  final double? volume;

  /// Cumulative traded amount in 万元, `null` when unknown.
  final double? amount;

  /// Turnover rate percentage, `null` when unknown.
  final double? turnoverRate;

  /// Price/earnings ratio (TTM), `null` when unknown.
  final double? peTtm;

  /// Intraday amplitude percentage, `null` when unknown.
  final double? amplitude;

  /// Total market capitalization in 亿元, `null` when unknown.
  final double? marketCap;

  /// Limit-up price for today (A-shares), `null` when unknown.
  final double? limitUpPrice;

  /// Limit-down price for today (A-shares), `null` when unknown.
  final double? limitDownPrice;

  /// Volume ratio (量比), `null` when unknown.
  final double? volumeRatio;

  /// Quote timestamp reported by the feed.
  final DateTime updatedAt;
}

/// Aggregated statistics over the recent daily K-line series.
class KlineSummary {
  const KlineSummary({
    required this.high30d,
    required this.low30d,
    required this.ma20,
    required this.recentCloses,
  });

  /// Highest price across the fetched daily bars.
  final double high30d;

  /// Lowest price across the fetched daily bars.
  final double low30d;

  /// Average of the last 20 closes (or fewer when less data is available).
  final double ma20;

  /// Close prices in chronological order.
  final List<double> recentCloses;
}
