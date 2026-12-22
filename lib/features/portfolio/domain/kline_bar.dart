/// A single daily K-line bar (前复权) for one security.
class KlineBar {
  const KlineBar({
    required this.date,
    required this.open,
    required this.close,
    required this.high,
    required this.low,
    required this.volume,
  });

  /// Trading date of the bar.
  final DateTime date;

  /// Opening price.
  final double open;

  /// Closing price.
  final double close;

  /// Intraday high.
  final double high;

  /// Intraday low.
  final double low;

  /// Volume in lots (手).
  final double volume;

  /// Whether the bar closed up (red) or flat, using the A-share convention
  /// where a close at/above the previous close counts as rising.
  bool isUp(KlineBar? previous) {
    final reference = previous?.close;
    if (reference == null || !reference.isFinite || reference <= 0) {
      return close >= open;
    }
    return close >= reference;
  }
}

/// Computes the simple moving average of [closes] over the last [period]
/// entries ending at (and including) [endIndex].
///
/// Returns `null` when [endIndex] is out of range or fewer than [period]
/// values are available.
double? simpleMovingAverage(List<double> closes, int period, int endIndex) {
  if (period <= 0 || endIndex < period - 1 || endIndex >= closes.length) {
    return null;
  }
  var sum = 0.0;
  for (var i = endIndex - period + 1; i <= endIndex; i++) {
    final value = closes[i];
    if (!value.isFinite) {
      return null;
    }
    sum += value;
  }
  return sum / period;
}
