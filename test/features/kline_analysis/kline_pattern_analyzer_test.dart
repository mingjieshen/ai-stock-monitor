import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/kline_analysis/domain/kline_pattern_analyzer.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/kline_bar.dart';

void main() {
  KlineBar bar(
    int day,
    double open,
    double close, {
    double? high,
    double? low,
    double volume = 10000,
  }) {
    return KlineBar(
      date: DateTime(2025, 1, 1).add(Duration(days: day)),
      open: open,
      close: close,
      high: high ?? (open > close ? open : close),
      low: low ?? (open > close ? close : open),
      volume: volume,
    );
  }

  /// Steady decline of [count] bars from [start] to [end] (small bodies).
  List<KlineBar> decline(int count, double start, double end) {
    final bars = <KlineBar>[];
    for (var i = 0; i < count; i++) {
      final prev = bars.isEmpty ? start : bars.last.close;
      final close = start + (end - start) * (i + 1) / count;
      bars.add(bar(i, prev + 0.02, close));
    }
    return bars;
  }

  List<KlineBar> rise(int count, double start, double end, {int dayOffset = 0}) {
    final bars = <KlineBar>[];
    for (var i = 0; i < count; i++) {
      final prev = bars.isEmpty ? start : bars.last.close;
      final close = start + (end - start) * (i + 1) / count;
      bars.add(bar(dayOffset + i, prev - 0.02, close));
    }
    return bars;
  }

  test('returns empty for fewer than 25 bars', () {
    expect(KlinePatternAnalyzer.analyze(decline(20, 10, 9)).isEmpty, isTrue);
  });

  test('recognizes a hammer after a decline', () {
    final bars = decline(30, 10, 9);
    // Long lower shadow (>= 2x body), tiny upper shadow, after decline.
    bars.add(bar(30, 9.0, 9.1, high: 9.1, low: 8.7));
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any((finding) => finding.name == '锤子线'),
      isTrue,
    );
    expect(
      result.findings
          .firstWhere((finding) => finding.name == '锤子线')
          .direction,
      FindingDirection.bullish,
    );
  });

  test('recognizes a bullish engulfing after a decline', () {
    final bars = decline(30, 10, 9);
    // Bearish bar fully engulfed by the next bullish bar.
    bars.add(bar(30, 9.1, 9.0, high: 9.15, low: 8.95));
    bars.add(bar(31, 8.95, 9.15, high: 9.18, low: 8.9));
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any((finding) => finding.name == '看涨吞没'),
      isTrue,
    );
  });

  test('recognizes three white soldiers', () {
    final bars = decline(25, 10, 9.9);
    bars.add(bar(25, 9.8, 9.8));
    bars.add(bar(26, 9.8, 9.9));
    bars.add(bar(27, 9.8, 10.0));
    bars.add(bar(28, 9.8, 10.15));
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any((finding) => finding.name == '红三兵'),
      isTrue,
    );
  });

  test('recognizes a morning star after a decline', () {
    final bars = decline(30, 10, 9);
    // Big bearish, small-body gap down, big bullish closing above midpoint.
    bars.add(bar(30, 9.2, 8.9, high: 9.25, low: 8.85));
    bars.add(bar(31, 8.85, 8.88, high: 8.9, low: 8.8));
    bars.add(bar(32, 8.9, 9.1, high: 9.12, low: 8.85));
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any((finding) => finding.name == '早晨之星'),
      isTrue,
    );
  });

  test('recognizes a dark cloud cover after a rise', () {
    final bars = rise(30, 9, 10);
    bars.add(bar(30, 10.0, 10.3, high: 10.32, low: 9.95));
    bars.add(bar(31, 10.35, 10.05, high: 10.38, low: 10.0));
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any((finding) => finding.name == '乌云盖顶'),
      isTrue,
    );
  });

  test('recognizes doji and shooting star variants', () {
    // Doji: tiny body, visible shadows.
    final dojiBars = decline(30, 10, 9.5);
    dojiBars.add(bar(30, 9.4, 9.42, high: 9.6, low: 9.2));
    final dojiResult = KlinePatternAnalyzer.analyze(dojiBars);
    expect(
      dojiResult.findings.any((finding) => finding.name == '十字星'),
      isTrue,
    );

    // Shooting star: long upper shadow after a rise.
    final starBars = rise(30, 9, 10);
    starBars.add(bar(30, 10.0, 9.9, high: 10.4, low: 10.0));
    final starResult = KlinePatternAnalyzer.analyze(starBars);
    expect(
      starResult.findings.any((finding) => finding.name == '射击之星'),
      isTrue,
    );
  });

  test('recognizes MA bullish arrangement on a long uptrend', () {
    final bars = rise(70, 9, 11);
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any((finding) => finding.name == '均线多头排列'),
      isTrue,
    );
    expect(result.ma60, isNotNull);
  });

  test('recognizes a recent golden cross after a V-shaped turn', () {
    final bars = decline(35, 12, 10);
    final offset = bars.length;
    bars.addAll(<KlineBar>[
      bar(offset, 10.2, 10.4),
      bar(offset + 1, 10.4, 10.8),
      bar(offset + 2, 10.8, 11.2),
      bar(offset + 3, 11.2, 11.6),
      bar(offset + 4, 11.6, 12.0),
    ]);
    final result = KlinePatternAnalyzer.analyze(bars);
    expect(
      result.findings.any(
        (finding) => finding.name.startsWith('均线金叉'),
      ),
      isTrue,
    );
  });

  test('recognizes volume surges and pullbacks on shrinking volume', () {
    // Volume surge on an up day.
    final surgeBars = decline(25, 10, 9.5);
    surgeBars.add(bar(25, 9.5, 9.7, volume: 40000));
    final surge = KlinePatternAnalyzer.analyze(surgeBars);
    expect(
      surge.findings.any((finding) => finding.name == '放量上涨'),
      isTrue,
    );

    // Pullback on shrinking volume above the 20-day MA.
    final pullbackBars = rise(40, 9, 11);
    pullbackBars.add(bar(40, 11.0, 10.9, volume: 5000));
    final pullback = KlinePatternAnalyzer.analyze(pullbackBars);
    expect(
      pullback.findings.any((finding) => finding.name == '缩量回调'),
      isTrue,
    );
  });

  test('reports 20-day support and resistance levels', () {
    final bars = decline(30, 10, 9);
    final result = KlinePatternAnalyzer.analyze(bars);
    var minLow = double.infinity;
    var maxHigh = double.negativeInfinity;
    for (var i = bars.length - 20; i < bars.length; i++) {
      minLow = minLow < bars[i].low ? minLow : bars[i].low;
      maxHigh = maxHigh > bars[i].high ? maxHigh : bars[i].high;
    }
    expect(result.support20d, closeTo(minLow, 1e-9));
    expect(result.resistance20d, closeTo(maxHigh, 1e-9));
    expect(result.volumeRatio, closeTo(1.0, 1e-9));
  });
}
