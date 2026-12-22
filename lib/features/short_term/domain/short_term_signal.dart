import '../../portfolio/domain/kline_bar.dart';
import 'signal_backtester.dart';
import 'technical_indicators.dart';

/// Short-term trading signals derived from daily K-line technicals.
enum ShortTermSignalType {
  /// Oversold with early stabilization: watch for a bounce.
  oversoldBounceWatch,

  /// Low-position KDJ golden cross above the 5-day line: trial entry.
  trialEntry,

  /// Short-term move already stretched: do not chase.
  noChase,

  /// No clear technical signal.
  neutral,
}

extension ShortTermSignalTypeX on ShortTermSignalType {
  String get label {
    switch (this) {
      case ShortTermSignalType.oversoldBounceWatch:
        return '超卖反弹观察';
      case ShortTermSignalType.trialEntry:
        return '短线试仓';
      case ShortTermSignalType.noChase:
        return '不宜追高';
      case ShortTermSignalType.neutral:
        return '中性观望';
    }
  }

  String get description {
    switch (this) {
      case ShortTermSignalType.oversoldBounceWatch:
        return '短线超卖后出现企稳迹象，可小仓位观察反弹；跌破支撑位应离场。';
      case ShortTermSignalType.trialEntry:
        return 'KDJ低位金叉且收盘站上5日线，属于短线试仓信号；破位立即离场。';
      case ShortTermSignalType.noChase:
        return '短期涨幅过快，此时追高风险大于收益；等回调且不破支撑再看。';
      case ShortTermSignalType.neutral:
        return '技术面无明确短线信号，观望为主，等待企稳或突破。';
    }
  }
}

/// Historical performance of one signal type on this stock.
class SignalHitRate {
  const SignalHitRate({
    required this.signalLabel,
    required this.occurrences,
    required this.wins,
    required this.winRatePct,
    required this.avgReturnPct,
    required this.barsScanned,
    required this.horizonDays,
  });

  /// Display label of the signal that was backtested.
  final String signalLabel;

  /// Number of signal occurrences with a complete forward window.
  final int occurrences;

  /// Occurrences whose net forward return was positive.
  final int wins;

  /// [wins] / [occurrences] × 100.
  final double winRatePct;

  /// Mean net forward return in percent, after the modelled round-trip cost.
  final double avgReturnPct;

  /// Number of daily bars scanned for occurrences.
  final int barsScanned;

  /// Forward horizon in trading days.
  final int horizonDays;
}

/// The complete short-term signal card content for one stock.
class ShortTermSignalResult {
  const ShortTermSignalResult({
    required this.type,
    required this.close,
    required this.support,
    required this.resistance,
    required this.ma20,
    this.hitRate,
    required this.barsCount,
  });

  final ShortTermSignalType type;

  /// Latest close used for the signal.
  final double close;

  /// Support level: the 20-day low (a natural bounce area for T trades).
  final double support;

  /// Resistance level: the 20-day high.
  final double resistance;

  /// 20-day moving average (trend reference).
  final double ma20;

  /// Backtested hit rate for [type] on this stock, or `null` when there are
  /// too few historical occurrences (or the type is neutral).
  final SignalHitRate? hitRate;

  /// Number of daily bars the signal was computed from.
  final int barsCount;

  String get title => type.label;
  String get description => type.description;
}

/// Signals that participate in the historical hit-rate backtest.
const List<ShortTermSignalType> backtestableSignalTypes =
    <ShortTermSignalType>[
  ShortTermSignalType.oversoldBounceWatch,
  ShortTermSignalType.trialEntry,
  ShortTermSignalType.noChase,
];

/// Minimum bars required to compute a signal (enough warmup plus history).
const int minSignalBars = 60;

/// Classifies bar index [t] using indicators computed from bars `0..t`
/// only — the same function powers the live signal and the look-ahead-free
/// backtest.
ShortTermSignalType signalTypeAt(
  IndicatorSeries indicators,
  List<KlineBar> bars,
  int t,
) {
  if (t < IndicatorSeries.warmupStart) {
    return ShortTermSignalType.neutral;
  }
  final bar = bars[t];
  final rsi = indicators.rsi[t];
  final j = indicators.kdjJ[t];
  final close = bar.close;

  // Rule 1: stretched move → don't chase. The upper band only counts when
  // the bands are actually open (on a perfectly flat series the band
  // collapses onto the price and must not trigger).
  if (rsi != null && rsi >= 75) {
    return ShortTermSignalType.noChase;
  }
  final bollUp = indicators.bollUp[t];
  final bollMid = indicators.bollMid[t];
  if (bollUp != null &&
      bollMid != null &&
      bollUp > bollMid &&
      close >= bollUp) {
    return ShortTermSignalType.noChase;
  }
  if (t >= 5) {
    final close5Ago = bars[t - 5].close;
    if (close5Ago > 0 && (close / close5Ago - 1) * 100 > 15) {
      return ShortTermSignalType.noChase;
    }
  }

  // Rule 2: oversold + a stabilizing up-day → bounce watch.
  final oversold = (rsi != null && rsi <= 25) || (j != null && j <= 0);
  if (oversold && close > bar.open) {
    return ShortTermSignalType.oversoldBounceWatch;
  }

  // Rule 3: low-position KDJ golden cross above the 5-day line → trial.
  final k = indicators.kdjK[t];
  final d = indicators.kdjD[t];
  final kPrev = t >= 1 ? indicators.kdjK[t - 1] : null;
  final dPrev = t >= 1 ? indicators.kdjD[t - 1] : null;
  final goldenCross = k != null &&
      d != null &&
      kPrev != null &&
      dPrev != null &&
      kPrev <= dPrev &&
      k > d;
  final ma5 = indicators.ma5[t];
  if (goldenCross && (j == null || j < 80) && ma5 != null && close > ma5) {
    return ShortTermSignalType.trialEntry;
  }

  return ShortTermSignalType.neutral;
}

/// Computes the current short-term signal plus support/resistance levels.
///
/// When [backtester] is supplied, also backtests [type] over the same bars
/// and attaches the hit-rate statistics. Returns `null` when fewer than
/// [minSignalBars] bars are available.
ShortTermSignalResult? computeShortTermSignal(
  List<KlineBar> bars, {
  SignalBacktester? backtester,
}) {
  if (bars.length < minSignalBars) {
    return null;
  }
  final indicators = IndicatorSeries.compute(bars);
  final t = bars.length - 1;
  final type = signalTypeAt(indicators, bars, t);

  var support = bars[t].low;
  var resistance = bars[t].high;
  for (var i = t; i > t - 20 && i >= 0; i--) {
    if (bars[i].low < support) {
      support = bars[i].low;
    }
    if (bars[i].high > resistance) {
      resistance = bars[i].high;
    }
  }

  return ShortTermSignalResult(
    type: type,
    close: bars[t].close,
    support: support,
    resistance: resistance,
    ma20: indicators.ma20[t] ?? bars[t].close,
    hitRate: backtester?.run(bars, type),
    barsCount: bars.length,
  );
}
