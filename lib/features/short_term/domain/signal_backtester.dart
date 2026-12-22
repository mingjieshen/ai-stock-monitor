import '../../portfolio/domain/kline_bar.dart';
import 'short_term_signal.dart';
import 'technical_indicators.dart';

/// Backtests one signal type over a stock's own daily history.
///
/// Every signal is evaluated with indicators computed from data up to and
/// including the signal day only (the indicator series is causal), so there
/// is no look-ahead. The forward return is measured over [horizonDays]
/// trading days and reduced by [roundTripCostPct] — an estimate of the
/// buy-and-sell commission plus stamp duty for one A-share round trip
/// (2023-08 halving applied). Returns are NOT annualized.
class SignalBacktester {
  const SignalBacktester({
    this.horizonDays = 1,
    this.roundTripCostPct = 0.15,
    this.minOccurrences = 3,
  });

  /// Forward horizon in trading days.
  final int horizonDays;

  /// Modelled round-trip trading cost in percent, deducted from every trade.
  final double roundTripCostPct;

  /// Below this many occurrences no statistics are reported.
  final int minOccurrences;

  /// Runs the backtest for [type] over [bars]. Returns `null` when fewer
  /// than [minOccurrences] signal occurrences have a complete forward
  /// window, or when [type] is not backtestable.
  SignalHitRate? run(List<KlineBar> bars, ShortTermSignalType type) {
    if (!backtestableSignalTypes.contains(type)) {
      return null;
    }
    if (bars.length < minSignalBars) {
      return null;
    }
    final indicators = IndicatorSeries.compute(bars);

    var occurrences = 0;
    var wins = 0;
    var returnSum = 0.0;
    for (var t = IndicatorSeries.warmupStart;
        t + horizonDays < bars.length;
        t++) {
      if (signalTypeAt(indicators, bars, t) != type) {
        continue;
      }
      final entry = bars[t].close;
      final exit = bars[t + horizonDays].close;
      if (entry <= 0 || exit <= 0) {
        continue;
      }
      final netReturnPct = (exit / entry - 1) * 100 - roundTripCostPct;
      occurrences++;
      returnSum += netReturnPct;
      if (netReturnPct > 0) {
        wins++;
      }
    }

    if (occurrences < minOccurrences) {
      return null;
    }
    return SignalHitRate(
      signalLabel: type.label,
      occurrences: occurrences,
      wins: wins,
      winRatePct: wins / occurrences * 100,
      avgReturnPct: returnSum / occurrences,
      barsScanned: bars.length,
      horizonDays: horizonDays,
    );
  }
}
