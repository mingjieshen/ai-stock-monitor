import 'holding.dart';
import 'kline_bar.dart';

/// One point of the portfolio market-value curve.
class PortfolioPoint {
  const PortfolioPoint({required this.date, required this.value});

  final DateTime date;

  /// Portfolio market value (Σ shares × close) on [date], in 元.
  final double value;
}

/// Builds the portfolio market-value series from per-holding daily K-lines.
///
/// Dates are the union of every holding's trading days, sorted ascending.
/// A holding contributes `shares × close` on days it has a bar; on missing
/// days its last known close is carried forward (forward fill), and days
/// before its first bar contribute nothing.
List<PortfolioPoint> buildPortfolioSeries({
  required List<Holding> holdings,
  required Map<String, List<KlineBar>> klines,
}) {
  // Collect and sort the union of all trading dates.
  final dateSet = <DateTime>{};
  for (final holding in holdings) {
    final bars = klines[holding.fullSymbol] ?? const <KlineBar>[];
    for (final bar in bars) {
      dateSet.add(bar.date);
    }
  }
  if (dateSet.isEmpty) {
    return const <PortfolioPoint>[];
  }
  final dates = dateSet.toList()..sort();

  // Chronological close lookup per holding with an advancing pointer so the
  // whole build stays O(dates × holdings).
  final closes = <String, List<double>>{
    for (final holding in holdings)
      holding.fullSymbol: (klines[holding.fullSymbol] ?? const <KlineBar>[])
          .map((bar) => bar.close)
          .toList(),
  };
  final barDates = <String, List<DateTime>>{
    for (final holding in holdings)
      holding.fullSymbol: (klines[holding.fullSymbol] ?? const <KlineBar>[])
          .map((bar) => bar.date)
          .toList(),
  };
  final pointers = <String, int>{
    for (final holding in holdings) holding.fullSymbol: 0,
  };

  final points = <PortfolioPoint>[];
  for (final date in dates) {
    var value = 0.0;
    for (final holding in holdings) {
      final symbol = holding.fullSymbol;
      final datesForHolding = barDates[symbol] ?? const <DateTime>[];
      var pointer = pointers[symbol] ?? 0;
      while (pointer < datesForHolding.length &&
          !datesForHolding[pointer].isAfter(date)) {
        pointer++;
      }
      pointers[symbol] = pointer;
      if (pointer == 0) {
        continue; // before the first bar: no position history.
      }
      final close = (closes[symbol] ?? const <double>[])[pointer - 1];
      if (close.isFinite) {
        value += close * holding.shares;
      }
    }
    points.add(PortfolioPoint(date: date, value: value));
  }
  return points;
}

/// Day-over-day change percentage between two portfolio values.
///
/// Returns `null` when [previous] is not positive.
double? portfolioChangePct(double value, double previous) {
  if (!value.isFinite || !previous.isFinite || previous <= 0) {
    return null;
  }
  return (value - previous) / previous * 100;
}
