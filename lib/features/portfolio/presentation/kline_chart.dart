import 'package:material_ui/material_ui.dart';

import '../domain/kline_bar.dart';

/// Y position for the「最新价」label on the price axis, nudged away from the
/// nearest grid-price label when the two would overlap.
///
/// When the latest price sits at (or near) the bottom of the visible range,
/// both labels clamp to the same `mainHeight - 12` position and are painted
/// on top of each other; this helper shifts the latest-price label up by one
/// label height in that case.
@visibleForTesting
double klineLatestLabelY({
  required double lastY,
  required double mainHeight,
}) {
  var y = (lastY - 6).clamp(2.0, mainHeight - 12).toDouble();
  for (var i = 0; i <= 4; i++) {
    final gridY = (mainHeight * i / 4 - 6).clamp(2.0, mainHeight - 12).toDouble();
    if ((y - gridY).abs() < 14) {
      y = (gridY - 14).clamp(2.0, mainHeight - 12).toDouble();
    }
  }
  return y;
}

/// A-share style daily candlestick chart with MA5/MA10/MA20/MA60 overlays
/// and a volume sub-chart.
///
/// Chinese market convention: red candles for up days, green for down days.
/// The chart scrolls horizontally; every bar occupies [candleSlotWidth]
/// logical pixels. Tapping a candle selects it (crosshair + [onBarTap]),
/// tapping the same candle again clears the selection.
class KlineChart extends StatelessWidget {
  const KlineChart({
    super.key,
    required this.bars,
    this.legend = true,
    this.showDateAxis = false,
    this.selectedIndex,
    this.onBarTap,
    this.height = 340,
    this.candleSlotWidth = 9,
  });

  static const double mainChartFraction = 0.72;

  /// Width of the fixed price-axis column on the right side of the canvas.
  static const double axisWidth = 76;

  final List<KlineBar> bars;

  /// Whether to render the MA legend row above the chart.
  final bool legend;

  /// Whether to draw date labels under the volume chart (fullscreen mode).
  final bool showDateAxis;

  /// Index of the candle under inspection; the painter draws a crosshair.
  final int? selectedIndex;

  /// Called with the tapped bar index, or `null` when the selection was
  /// cleared by tapping the selected candle again.
  final ValueChanged<int?>? onBarTap;

  /// Total chart height (legend excluded).
  final double height;

  /// Horizontal slot width per candle in logical pixels.
  final double candleSlotWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final closes = <double>[for (final bar in bars) bar.close];
    final lastIndex = closes.length - 1;
    final ma5 = simpleMovingAverage(closes, 5, lastIndex);
    final ma10 = simpleMovingAverage(closes, 10, lastIndex);
    final ma20 = simpleMovingAverage(closes, 20, lastIndex);
    final ma60 = simpleMovingAverage(closes, 60, lastIndex);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (legend) _LegendRow(ma5: ma5, ma10: ma10, ma20: ma20, ma60: ma60),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) {
                if (onBarTap == null || bars.isEmpty) {
                  return;
                }
                // Taps inside the price-axis column are ignored.
                if (details.localPosition.dx >= bars.length * candleSlotWidth) {
                  return;
                }
                final rawIndex = (details.localPosition.dx / candleSlotWidth)
                    .floor();
                final index = rawIndex.clamp(0, bars.length - 1);
                onBarTap!(index == selectedIndex ? null : index);
              },
              child: CustomPaint(
                // Extra `axisWidth` keeps the last candles from being drawn
                // underneath the right-side price labels.
                size: Size(
                  bars.length * candleSlotWidth + axisWidth,
                  height,
                ),
                painter: _KlinePainter(
                  bars: bars,
                  ma5: ma5,
                  ma10: ma10,
                  ma20: ma20,
                  ma60: ma60,
                  slotWidth: candleSlotWidth,
                  mainFraction: mainChartFraction,
                  selectedIndex: selectedIndex,
                  showDateAxis: showDateAxis,
                  textColor: theme.colorScheme.onSurfaceVariant,
                  gridColor: theme.colorScheme.outlineVariant,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Compact info card for a selected K-line bar.
class KlineBarInfoCard extends StatelessWidget {
  const KlineBarInfoCard({
    super.key,
    required this.bar,
    required this.previous,
  });

  final KlineBar bar;

  /// The bar before [bar], used to compute the day-over-day change.
  final KlineBar? previous;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUp = bar.isUp(previous);
    final changeColor = isUp
        ? _upColor
        : _downColor;
    double? changePct;
    if (previous != null && previous!.close > 0) {
      changePct = (bar.close - previous!.close) / previous!.close * 100;
    }
    final dateText =
        '${bar.date.year}-${bar.date.month.toString().padLeft(2, '0')}-'
        '${bar.date.day.toString().padLeft(2, '0')}';

    Widget cell(String label, String value, {Color? color}) {
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.touch_app, size: 14, color: theme.colorScheme.primary),
              const SizedBox(width: 4),
              Text(
                dateText,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (changePct != null)
                Text(
                  '${changePct >= 0 ? '+' : ''}${changePct.toStringAsFixed(2)}%',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: changeColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              cell('开盘', bar.open.toStringAsFixed(2)),
              cell('最高', bar.high.toStringAsFixed(2)),
              cell('最低', bar.low.toStringAsFixed(2)),
              cell('收盘', bar.close.toStringAsFixed(2), color: changeColor),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              cell('成交量', '${_formatLots(bar.volume)} 手'),
              cell('成交额参考', '—'),
              cell('换手参考', '—'),
              cell('', ''),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatLots(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)} 万';
    }
    return value.toStringAsFixed(0);
  }
}

class _LegendRow extends StatelessWidget {
  const _LegendRow({
    required this.ma5,
    required this.ma10,
    required this.ma20,
    required this.ma60,
  });

  final double? ma5;
  final double? ma10;
  final double? ma20;
  final double? ma60;

  static const Color _ma5Color = Color(0xFFE53935);
  static const Color _ma10Color = Color(0xFFFFB300);
  static const Color _ma20Color = Color(0xFF8E24AA);
  static const Color _ma60Color = Color(0xFF1E88E5);

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;

    Widget entry(String label, double? value, Color color) {
      return Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 8,
              height: 3,
              margin: const EdgeInsets.only(right: 4),
              color: color,
            ),
            Text(
              '$label ${value == null ? '--' : value.toStringAsFixed(2)}',
              style: style,
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: <Widget>[
          entry('MA5', ma5, _ma5Color),
          entry('MA10', ma10, _ma10Color),
          entry('MA20', ma20, _ma20Color),
          entry('MA60', ma60, _ma60Color),
        ],
      ),
    );
  }
}

class _KlinePainter extends CustomPainter {
  _KlinePainter({
    required this.bars,
    required this.ma5,
    required this.ma10,
    required this.ma20,
    required this.ma60,
    required this.slotWidth,
    required this.mainFraction,
    required this.selectedIndex,
    required this.showDateAxis,
    required this.textColor,
    required this.gridColor,
  });

  final List<KlineBar> bars;
  final double? ma5;
  final double? ma10;
  final double? ma20;
  final double? ma60;
  final double slotWidth;
  final double mainFraction;
  final int? selectedIndex;
  final bool showDateAxis;
  final Color textColor;
  final Color gridColor;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);
  static const Color _ma5Color = Color(0xFFE53935);
  static const Color _ma10Color = Color(0xFFFFB300);
  static const Color _ma20Color = Color(0xFF8E24AA);
  static const Color _ma60Color = Color(0xFF1E88E5);
  static const Color _crosshairColor = Color(0xFF90A4AE);
  static const double _axisWidth = KlineChart.axisWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) {
      return;
    }
    final dateAxisHeight = showDateAxis ? 18.0 : 0.0;
    final mainHeight = (size.height - dateAxisHeight) * mainFraction;
    final volumeTop = mainHeight + 14;
    final volumeHeight =
        size.height - dateAxisHeight - volumeTop - (showDateAxis ? 4 : 20);
    final plotRight = size.width - _axisWidth;
    final candleWidth = slotWidth * 0.72;

    // --- price range across bars and visible MAs ---
    var minPrice = bars.first.low;
    var maxPrice = bars.first.high;
    for (final bar in bars) {
      if (bar.low < minPrice) {
        minPrice = bar.low;
      }
      if (bar.high > maxPrice) {
        maxPrice = bar.high;
      }
    }
    for (final ma in <double?>[ma5, ma10, ma20, ma60]) {
      if (ma != null && ma.isFinite) {
        if (ma < minPrice) {
          minPrice = ma;
        }
        if (ma > maxPrice) {
          maxPrice = ma;
        }
      }
    }
    final padding = (maxPrice - minPrice) * 0.06;
    minPrice -= padding;
    maxPrice += padding;
    if (maxPrice <= minPrice) {
      maxPrice = minPrice + 1;
    }

    double yFor(double price) =>
        mainHeight - (price - minPrice) / (maxPrice - minPrice) * mainHeight;

    // --- grid lines and price labels ---
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 0.6;
    for (var i = 0; i <= 4; i++) {
      final ratio = i / 4;
      final y = mainHeight * ratio;
      canvas.drawLine(Offset(0, y), Offset(plotRight, y), gridPaint);
      final price = maxPrice - (maxPrice - minPrice) * ratio;
      _drawText(
        canvas,
        price.toStringAsFixed(2),
        Offset(
          plotRight + 6,
          (y - 6).clamp(2.0, mainHeight - 12),
        ),
        textColor,
      );
    }

    // --- volume range ---
    var maxVolume = 0.0;
    for (final bar in bars) {
      if (bar.volume > maxVolume) {
        maxVolume = bar.volume;
      }
    }
    if (maxVolume <= 0) {
      maxVolume = 1;
    }

    // --- candles and volume bars ---
    for (var i = 0; i < bars.length; i++) {
      final bar = bars[i];
      final previous = i > 0 ? bars[i - 1] : null;
      final isUp = bar.isUp(previous);
      final color = isUp ? _upColor : _downColor;
      final x = i * slotWidth + slotWidth / 2;
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1;

      // Wick
      canvas.drawLine(
        Offset(x, yFor(bar.high)),
        Offset(x, yFor(bar.low)),
        paint,
      );
      // Body
      final top = yFor(isUp ? bar.close : bar.open);
      final bottom = yFor(isUp ? bar.open : bar.close);
      final rect = Rect.fromLTRB(
        x - candleWidth / 2,
        top,
        x + candleWidth / 2,
        bottom + 1,
      );
      canvas.drawRect(rect, paint);

      // Volume bar
      final barVolumeHeight = bar.volume / maxVolume * volumeHeight;
      canvas.drawRect(
        Rect.fromLTRB(
          x - candleWidth / 2,
          volumeTop + volumeHeight - barVolumeHeight,
          x + candleWidth / 2,
          volumeTop + volumeHeight,
        ),
        Paint()..color = color.withValues(alpha: 0.75),
      );
    }

    // --- MA polylines ---
    final closes = <double>[for (final bar in bars) bar.close];
    void drawMa(double? ma, Color color) {
      if (ma == null) {
        return;
      }
      final path = Path();
      var started = false;
      for (var i = 0; i < bars.length; i++) {
        final value = simpleMovingAverage(closes, _maPeriodOf(ma), i);
        if (value == null) {
          continue;
        }
        final x = i * slotWidth + slotWidth / 2;
        final y = yFor(value);
        if (!started) {
          path.moveTo(x, y);
          started = true;
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
      );
    }

    drawMa(ma5, _ma5Color);
    drawMa(ma10, _ma10Color);
    drawMa(ma20, _ma20Color);
    drawMa(ma60, _ma60Color);

    // --- latest price dashed line ---
    final last = bars.last;
    final lastY = yFor(last.close);
    final dashedPaint = Paint()
      ..color = textColor.withValues(alpha: 0.6)
      ..strokeWidth = 0.8;
    var dx = 0.0;
    while (dx < plotRight) {
      canvas.drawLine(Offset(dx, lastY), Offset(dx + 4, lastY), dashedPaint);
      dx += 8;
    }
    _drawText(
      canvas,
      '最新 ${last.close.toStringAsFixed(2)}',
      Offset(
        plotRight + 6,
        klineLatestLabelY(lastY: lastY, mainHeight: mainHeight),
      ),
      last.isUp(bars.length > 1 ? bars[bars.length - 2] : null)
          ? _upColor
          : _downColor,
    );

    // --- volume label ---
    _drawText(canvas, '成交量', Offset(4, volumeTop - 12), textColor);

    // --- selection crosshair ---
    final selected = selectedIndex;
    if (selected != null && selected >= 0 && selected < bars.length) {
      final x = selected * slotWidth + slotWidth / 2;
      final crossPaint = Paint()
        ..color = _crosshairColor
        ..strokeWidth = 0.8;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, volumeTop + volumeHeight),
        crossPaint,
      );
      final bar = bars[selected];
      final barColor = bar.isUp(selected > 0 ? bars[selected - 1] : null)
          ? _upColor
          : _downColor;
      canvas.drawCircle(
        Offset(x, yFor(bar.close)),
        3,
        Paint()..color = barColor,
      );
      canvas.drawCircle(
        Offset(x, yFor(bar.close)),
        3,
        Paint()
          ..color = _crosshairColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }

    // --- date axis ---
    if (showDateAxis && bars.isNotEmpty) {
      final step = (bars.length / 5).ceil().clamp(1, bars.length);
      for (var i = 0; i < bars.length; i += step) {
        final bar = bars[i];
        final label =
            '${bar.date.month}/${bar.date.day}';
        _drawText(
          canvas,
          label,
          Offset(i * slotWidth + slotWidth / 2 - 14, size.height - 16),
          textColor,
        );
      }
    }
  }

  /// Maps a final MA value back to its period; fallback keeps drawing MA20
  /// windows. Used only for continuity of the polyline.
  int _maPeriodOf(double ma) {
    if (ma60 != null && (ma - ma60!).abs() < 1e-9) {
      return 60;
    }
    if (ma20 != null && (ma - ma20!).abs() < 1e-9) {
      return 20;
    }
    if (ma10 != null && (ma - ma10!).abs() < 1e-9) {
      return 10;
    }
    return 5;
  }

  void _drawText(Canvas canvas, String text, Offset offset, Color color) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: 10, color: color),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _KlinePainter oldDelegate) {
    return oldDelegate.bars != bars ||
        oldDelegate.ma5 != ma5 ||
        oldDelegate.ma20 != ma20 ||
        oldDelegate.selectedIndex != selectedIndex ||
        oldDelegate.textColor != textColor;
  }
}
