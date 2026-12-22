import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// One data point of a line series.
class LinePoint {
  const LinePoint({required this.date, required this.value});

  final DateTime date;
  final double value;
}

/// One line rendered by [MultiLineChart].
class LineSeries {
  const LineSeries({
    required this.label,
    required this.color,
    required this.points,
  });

  final String label;
  final Color color;
  final List<LinePoint> points;
}

/// Lightweight multi-series line chart with a fixed right-hand value axis.
///
/// Every series is normalized to `100` at its first point so curves with
/// different magnitudes (e.g. equity vs an index) can be compared directly.
/// Tapping inside the plot area shows the values of all series at the nearest
/// date above the chart.
class MultiLineChart extends StatefulWidget {
  const MultiLineChart({
    super.key,
    required this.series,
    this.height = 260,
    this.legendSpacing = 6,
    this.showTime = false,
  });

  final List<LineSeries> series;
  final double height;
  final double legendSpacing;

  /// Whether axis and inspection labels include `HH:mm` (for intraday series
  /// such as the AI paper-trading equity curve). Daily charts keep the
  /// default `MM-DD` labels.
  final bool showTime;

  @override
  State<MultiLineChart> createState() => _MultiLineChartState();
}

class _MultiLineChartState extends State<MultiLineChart> {
  /// Width reserved for the right-hand value labels (px).
  static const double _axisWidth = 64;

  int? _selectedIndex;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final series = <LineSeries>[
      for (final entry in widget.series)
        if (entry.points.length >= 2) entry,
    ];
    if (series.isEmpty) {
      return SizedBox(
        height: widget.height,
        child: Center(
          child: Text(
            '暂无曲线数据',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    final maxPoints = series
        .map((entry) => entry.points.length)
        .reduce(math.max);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 12,
          runSpacing: widget.legendSpacing,
          children: <Widget>[
            for (final entry in series)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: entry.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    entry.label,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, constraints) => GestureDetector(
            onTapUp: (details) => _handleTap(details.localPosition, constraints.maxWidth),
            child: SizedBox(
              height: widget.height,
              width: double.infinity,
              child: CustomPaint(
                painter: _MultiLinePainter(
                  series: series,
                  maxPoints: maxPoints,
                  selectedIndex: _selectedIndex,
                  axisWidth: _axisWidth,
                  gridColor: theme.colorScheme.outlineVariant,
                  labelStyle: theme.textTheme.labelSmall!.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 10,
                  ),
                  crosshairColor: theme.colorScheme.onSurfaceVariant,
                  showTime: widget.showTime,
                ),
              ),
            ),
          ),
        ),
        if (_selectedIndex != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _InspectCard(
              series: series,
              index: _selectedIndex!,
              showTime: widget.showTime,
            ),
          ),
      ],
    );
  }

  void _handleTap(Offset localPosition, double plotWidth) {
    final maxPoints = widget.series
        .map((entry) => entry.points.length)
        .fold(0, math.max);
    if (maxPoints < 2) {
      return;
    }
    if (localPosition.dx >= plotWidth - _axisWidth || localPosition.dx < 0) {
      return; // Ignore taps inside the axis label column.
    }
    final slot = (plotWidth - _axisWidth) / (maxPoints - 1);
    var index = (localPosition.dx / slot).round();
    index = index.clamp(0, maxPoints - 1);
    setState(() {
      if (_selectedIndex == index) {
        _selectedIndex = null; // Tap again to dismiss.
      } else {
        _selectedIndex = index;
      }
    });
  }
}

class _InspectCard extends StatelessWidget {
  const _InspectCard({
    required this.series,
    required this.index,
    required this.showTime,
  });

  final List<LineSeries> series;
  final int index;
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rows = <Widget>[];
    DateTime? date;
    for (final entry in series) {
      final points = entry.points;
      if (index >= points.length) {
        continue;
      }
      final point = points[index];
      date ??= point.date;
      final normalized = _normalizedValue(entry, index);
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(
            children: <Widget>[
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: entry.color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  entry.label,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Text(
                normalized == null
                    ? '--'
                    : normalized.toStringAsFixed(2),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: entry.color,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final label = date == null ? '' : _inspectDateLabel(date, showTime);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          ...rows,
        ],
      ),
    );
  }

  static double? _normalizedValue(LineSeries series, int index) {
    if (index >= series.points.length) {
      return null;
    }
    final base = series.points.first.value;
    if (!base.isFinite || base <= 0) {
      return null;
    }
    return series.points[index].value / base * 100;
  }

  static String _inspectDateLabel(DateTime date, bool showTime) {
    final base =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
    if (!showTime) {
      return base;
    }
    return '$base ${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }
}

class _MultiLinePainter extends CustomPainter {
  _MultiLinePainter({
    required this.series,
    required this.maxPoints,
    required this.selectedIndex,
    required this.axisWidth,
    required this.gridColor,
    required this.labelStyle,
    required this.crosshairColor,
    this.showTime = false,
  });

  final List<LineSeries> series;
  final int maxPoints;
  final int? selectedIndex;
  final double axisWidth;
  final Color gridColor;
  final TextStyle labelStyle;
  final Color crosshairColor;
  final bool showTime;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || maxPoints < 2) {
      return;
    }
    const leftPad = 8.0;
    const topPad = 8.0;
    const bottomPad = 24.0;
    final plotWidth = size.width - leftPad - axisWidth;
    final plotHeight = size.height - topPad - bottomPad;
    if (plotWidth <= 0 || plotHeight <= 0) {
      return;
    }
    final slot = plotWidth / (maxPoints - 1);

    // Collect normalized values (start = 100).
    final normalized = <List<double?>>[];
    var minValue = double.infinity;
    var maxValue = double.negativeInfinity;
    for (final entry in series) {
      final values = <double?>[];
      final base = entry.points.first.value;
      for (final point in entry.points) {
        if (!base.isFinite || base <= 0 || !point.value.isFinite) {
          values.add(null);
          continue;
        }
        final value = point.value / base * 100;
        values.add(value);
        minValue = math.min(minValue, value);
        maxValue = math.max(maxValue, value);
      }
      normalized.add(values);
    }
    if (!minValue.isFinite || !maxValue.isFinite) {
      return;
    }
    var range = maxValue - minValue;
    if (range < 1e-6) {
      range = 1;
    }
    minValue -= range * 0.08;
    maxValue += range * 0.08;
    range = maxValue - minValue;

    double yOf(double value) =>
        topPad + (maxValue - value) / range * plotHeight;
    double xOf(int index) => leftPad + index * slot;

    // Horizontal grid lines (4) with value labels. Precision adapts to the
    // displayed range so tiny moves around 100 (AI equity curve) still show
    // distinct tick labels instead of five identical "100.0"s.
    final decimals = range >= 5 ? 1 : (range >= 0.5 ? 2 : 3);
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final value = minValue + range * i / 4;
      final y = yOf(value);
      canvas.drawLine(
        Offset(leftPad, y),
        Offset(leftPad + plotWidth, y),
        gridPaint,
      );
      final textPainter = TextPainter(
        text: TextSpan(
          text: value.toStringAsFixed(decimals),
          style: labelStyle,
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final textY = (y - textPainter.height / 2).clamp(
        0.0,
        size.height - textPainter.height,
      );
      textPainter.paint(
        canvas,
        Offset(leftPad + plotWidth + 4, textY.toDouble()),
      );
    }

    // Date labels: first / middle / last.
    final labels = <String, double>{};
    if (showTime) {
      final longest = series.reduce(
        (a, b) => a.points.length >= b.points.length ? a : b,
      );
      final midIndex = maxPoints ~/ 2;
      final firstPoint = longest.points.first;
      final midPoint = midIndex < longest.points.length
          ? longest.points[midIndex]
          : longest.points.last;
      final lastPoint = longest.points.last;
      labels[_dateLabel(firstPoint.date, showTime: true)] = xOf(0);
      labels[_dateLabel(midPoint.date, showTime: true)] = xOf(midIndex);
      labels[_dateLabel(lastPoint.date, showTime: true)] = xOf(maxPoints - 1);
    } else {
      final firstDate = series.first.points.first.date;
      final lastDate = series
          .map((entry) => entry.points.last.date)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      labels[_dateLabel(firstDate)] = xOf(0);
      labels[_dateLabel(_midDate(firstDate, lastDate))] = xOf(maxPoints ~/ 2);
      labels[_dateLabel(lastDate)] = xOf(maxPoints - 1);
    }
    for (final entry in labels.entries) {
      final textPainter = TextPainter(
        text: TextSpan(text: entry.key, style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      final x = (entry.value - textPainter.width / 2).clamp(
        0.0,
        size.width - textPainter.width,
      );
      textPainter.paint(canvas, Offset(x.toDouble(), size.height - 18));
    }

    // Series polylines.
    for (var s = 0; s < series.length; s++) {
      final values = normalized[s];
      final paint = Paint()
        ..color = series[s].color
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round;
      final path = Path();
      var started = false;
      for (var i = 0; i < values.length; i++) {
        final value = values[i];
        if (value == null) {
          continue;
        }
        final point = Offset(xOf(i), yOf(value));
        if (!started) {
          path.moveTo(point.dx, point.dy);
          started = true;
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(path, paint);
    }

    // Crosshair at the selected index.
    final selected = selectedIndex;
    if (selected != null && selected >= 0 && selected < maxPoints) {
      final x = xOf(selected);
      final crosshairPaint = Paint()
        ..color = crosshairColor
        ..strokeWidth = 1;
      canvas.drawLine(
        Offset(x, topPad),
        Offset(x, topPad + plotHeight),
        crosshairPaint,
      );
      for (final values in normalized) {
        if (selected >= values.length || values[selected] == null) {
          continue;
        }
        canvas.drawCircle(
          Offset(x, yOf(values[selected]!)),
          4,
          Paint()..color = crosshairColor,
        );
      }
    }
  }

  static String _dateLabel(DateTime date, {bool showTime = false}) {
    final base =
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
    if (!showTime) {
      return base;
    }
    return '$base ${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  static DateTime _midDate(DateTime first, DateTime last) =>
      DateTime.fromMillisecondsSinceEpoch(
        (first.millisecondsSinceEpoch + last.millisecondsSinceEpoch) ~/ 2,
      );

  @override
  bool shouldRepaint(covariant _MultiLinePainter oldDelegate) {
    return oldDelegate.selectedIndex != selectedIndex ||
        oldDelegate.maxPoints != maxPoints ||
        oldDelegate.showTime != showTime ||
        !listEquals(oldDelegate.series, series);
  }
}
