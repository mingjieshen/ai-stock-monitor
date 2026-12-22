import 'dart:math' as math;

import '../../portfolio/domain/kline_bar.dart';

/// Per-index technical indicator values for a daily K-line series.
///
/// Every list is aligned with [KlineBar] indices: position `t` holds the
/// indicator value computed from bars `0..t` only (all indicators below are
/// causal), or `null` where the indicator has not warmed up yet. Computing
/// the whole series once and reading index `t` is therefore look-ahead free.
class IndicatorSeries {
  IndicatorSeries(int length)
      : rsi = List<double?>.filled(length, null),
        kdjK = List<double?>.filled(length, null),
        kdjD = List<double?>.filled(length, null),
        kdjJ = List<double?>.filled(length, null),
        macdDif = List<double?>.filled(length, null),
        macdDea = List<double?>.filled(length, null),
        macdHist = List<double?>.filled(length, null),
        bollMid = List<double?>.filled(length, null),
        bollUp = List<double?>.filled(length, null),
        bollDn = List<double?>.filled(length, null),
        ma5 = List<double?>.filled(length, null),
        ma10 = List<double?>.filled(length, null),
        ma20 = List<double?>.filled(length, null);

  /// RSI(6), Wilder smoothing.
  final List<double?> rsi;

  /// KDJ(9,3,3) — K / D / J lines.
  final List<double?> kdjK;
  final List<double?> kdjD;
  final List<double?> kdjJ;

  /// MACD(12,26,9) — DIF / DEA / histogram (histogram = 2 × (DIF − DEA),
  /// the A-share convention).
  final List<double?> macdDif;
  final List<double?> macdDea;
  final List<double?> macdHist;

  /// Bollinger bands (20, 2).
  final List<double?> bollMid;
  final List<double?> bollUp;
  final List<double?> bollDn;

  /// Simple moving averages.
  final List<double?> ma5;
  final List<double?> ma10;
  final List<double?> ma20;

  /// First bar index where every indicator used by the signal rules has a
  /// value (MACD DEA needs the longest warmup).
  static const int warmupStart = 40;

  /// Computes all indicators over [bars]. Bars must be chronological.
  static IndicatorSeries compute(List<KlineBar> bars) {
    final series = IndicatorSeries(bars.length);
    final closes = <double>[for (final bar in bars) bar.close];
    final highs = <double>[for (final bar in bars) bar.high];
    final lows = <double>[for (final bar in bars) bar.low];

    // MAs (reuse the shared SMA helper).
    for (var t = 0; t < bars.length; t++) {
      series.ma5[t] = simpleMovingAverage(closes, 5, t);
      series.ma10[t] = simpleMovingAverage(closes, 10, t);
      series.ma20[t] = simpleMovingAverage(closes, 20, t);
    }

    // RSI(6) with Wilder smoothing. A flat series is neutral (50), not 100.
    if (closes.length >= 2) {
      var avgGain = 0.0;
      var avgLoss = 0.0;
      for (var i = 1; i < closes.length; i++) {
        final change = closes[i] - closes[i - 1];
        final gain = change > 0 ? change : 0.0;
        final loss = change < 0 ? -change : 0.0;
        if (i <= 6) {
          avgGain += gain;
          avgLoss += loss;
          if (i == 6) {
            avgGain /= 6;
            avgLoss /= 6;
          }
        } else {
          avgGain = (avgGain * 5 + gain) / 6;
          avgLoss = (avgLoss * 5 + loss) / 6;
        }
        if (avgGain == 0 && avgLoss == 0) {
          series.rsi[i] = 50.0;
        } else if (avgLoss == 0) {
          series.rsi[i] = 100.0;
        } else {
          series.rsi[i] = 100 - 100 / (1 + avgGain / avgLoss);
        }
      }
    }

    // KDJ(9,3,3).
    var k = 50.0;
    var d = 50.0;
    for (var t = 0; t < bars.length; t++) {
      if (t >= 8) {
        final windowLow = _minOf(lows, t - 8, t);
        final windowHigh = _maxOf(highs, t - 8, t);
        final range = windowHigh - windowLow;
        final rsv = range <= 0 ? 50.0 : (closes[t] - windowLow) / range * 100;
        k = k * 2 / 3 + rsv / 3;
        d = d * 2 / 3 + k / 3;
        series.kdjK[t] = k;
        series.kdjD[t] = d;
        series.kdjJ[t] = 3 * k - 2 * d;
      }
    }

    // MACD(12,26,9). The DEA smoothing starts at the first valid DIF so the
    // warmup range (indices < 26) does not pollute it with zeros.
    final ema12 = _ema(closes, 12);
    final ema26 = _ema(closes, 26);
    final difs = List<double?>.filled(bars.length, null);
    for (var t = 0; t < bars.length; t++) {
      if (ema12[t] != null && ema26[t] != null) {
        difs[t] = ema12[t]! - ema26[t]!;
      }
    }
    const deaPeriod = 9;
    final deaAlpha = 2 / (deaPeriod + 1);
    final dea = List<double?>.filled(bars.length, null);
    double? deaValue;
    var deaSamples = 0;
    for (var t = 0; t < bars.length; t++) {
      final dif = difs[t];
      if (dif == null) {
        continue;
      }
      deaValue = deaValue == null ? dif : dif * deaAlpha + deaValue * (1 - deaAlpha);
      deaSamples++;
      if (deaSamples >= deaPeriod) {
        dea[t] = deaValue;
      }
    }
    for (var t = 0; t < bars.length; t++) {
      final dif = difs[t];
      final deaAt = dea[t];
      if (dif == null || deaAt == null) {
        continue;
      }
      series.macdDif[t] = dif;
      series.macdDea[t] = deaAt;
      series.macdHist[t] = 2 * (dif - deaAt);
    }

    // Bollinger bands (20, 2).
    for (var t = 19; t < bars.length; t++) {
      final mean = simpleMovingAverage(closes, 20, t);
      if (mean == null) {
        continue;
      }
      var variance = 0.0;
      for (var i = t - 19; i <= t; i++) {
        final diff = closes[i] - mean;
        variance += diff * diff;
      }
      final std = math.sqrt(variance / 20);
      series.bollMid[t] = mean;
      series.bollUp[t] = mean + 2 * std;
      series.bollDn[t] = mean - 2 * std;
    }

    return series;
  }

  /// Exponential moving average with [period], seeded by the first value.
  static List<double?> _ema(List<double> values, int period) {
    final result = List<double?>.filled(values.length, null);
    if (values.isEmpty) {
      return result;
    }
    final alpha = 2 / (period + 1);
    var ema = values.first;
    result[0] = ema;
    for (var t = 1; t < values.length; t++) {
      ema = values[t] * alpha + ema * (1 - alpha);
      if (t >= period - 1) {
        result[t] = ema;
      }
    }
    return result;
  }

  static double _minOf(List<double> values, int start, int end) {
    var result = values[start];
    for (var i = start + 1; i <= end; i++) {
      if (values[i] < result) {
        result = values[i];
      }
    }
    return result;
  }

  static double _maxOf(List<double> values, int start, int end) {
    var result = values[start];
    for (var i = start + 1; i <= end; i++) {
      if (values[i] > result) {
        result = values[i];
      }
    }
    return result;
  }
}
