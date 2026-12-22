import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/holding.dart';
import '../domain/kline_bar.dart';
import '../domain/portfolio_series.dart';
import '../domain/quote.dart';
import 'portfolio_screen.dart'
    show
        PortfolioSummary,
        holdingsProvider,
        quoteClientProvider,
        quotesProvider;

/// Portfolio overview: overall market-value trend chart (built from each
/// holding's daily K-line) with tap-to-inspect, summary statistics and the
/// holding weight breakdown.
class PortfolioOverviewScreen extends ConsumerStatefulWidget {
  const PortfolioOverviewScreen({super.key});

  @override
  ConsumerState<PortfolioOverviewScreen> createState() =>
      _PortfolioOverviewScreenState();
}

class _PortfolioOverviewScreenState
    extends ConsumerState<PortfolioOverviewScreen> {
  static const List<int> _periods = <int>[30, 60, 120];

  Map<String, List<KlineBar>> _klines = const <String, List<KlineBar>>{};
  int _period = 60;
  bool _loading = true;
  int? _selectedIndex;

  @override
  void initState() {
    super.initState();
    _loadKlines(_period);
  }

  Future<void> _loadKlines(int period) async {
    setState(() {
      _period = period;
      _loading = true;
      _selectedIndex = null;
    });
    final holdings = await ref.read(holdingsProvider.future);
    final client = ref.read(quoteClientProvider);
    final results = await Future.wait<MapEntry<String, List<KlineBar>>>(
      holdings.map((holding) async {
        final bars = await client.fetchDailyKline(
          holding.fullSymbol,
          count: period,
        );
        return MapEntry<String, List<KlineBar>>(holding.fullSymbol, bars);
      }),
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _klines = <String, List<KlineBar>>{
        for (final entry in results) entry.key: entry.value,
      };
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final holdingsAsync = ref.watch(holdingsProvider);
    final quotesAsync = ref.watch(quotesProvider);
    final holdings = holdingsAsync.value ?? const <Holding>[];
    final quotes = quotesAsync.value ?? const <String, StockQuote>{};
    final summary = PortfolioSummary.fromHoldings(holdings, quotes);
    final series = buildPortfolioSeries(holdings: holdings, klines: _klines);

    return Scaffold(
      appBar: AppBar(
        title: const Text('持仓总览'),
        actions: <Widget>[
          for (final period in _periods)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('$period日'),
                selected: _period == period,
                onSelected: (_) => _loadKlines(period),
                visualDensity: VisualDensity.compact,
              ),
            ),
        ],
      ),
      body: holdings.isEmpty
          ? const Center(child: Text('暂无持仓,请先在持仓页添加股票'))
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: <Widget>[
                _SummaryStats(summary: summary, series: series),
                _buildTrendSection(theme, series),
                _BuildupSection(holdings: holdings, quotes: quotes),
              ],
            ),
    );
  }

  Widget _buildTrendSection(
    ThemeData theme,
    List<PortfolioPoint> series,
  ) {
    final selected = _selectedIndex;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
              child: Text(
                '持仓市值走势',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (selected != null && selected < series.length)
              _SeriesInfoCard(
                point: series[selected],
                previous: selected > 0 ? series[selected - 1] : null,
                first: series.first,
              ),
            SizedBox(
              height: 260,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : series.isEmpty
                  ? const Center(child: Text('暂无走势数据'))
                  : _TrendChart(
                      series: series,
                      selectedIndex: selected,
                      onBarTap: (index) =>
                          setState(() => _selectedIndex = index),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Text(
                '点击曲线查看当日持仓市值与涨跌,再次点击取消',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Top statistics row: live market value, today's P&L, cumulative P&L and
/// the series range.
class _SummaryStats extends StatelessWidget {
  const _SummaryStats({required this.summary, required this.series});

  final PortfolioSummary summary;
  final List<PortfolioPoint> series;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    double? rangeHigh;
    double? rangeLow;
    for (final point in series) {
      if (rangeHigh == null || point.value > rangeHigh) {
        rangeHigh = point.value;
      }
      if (rangeLow == null || point.value < rangeLow) {
        rangeLow = point.value;
      }
    }
    final first = series.isEmpty ? null : series.first.value;
    final last = series.isEmpty ? null : series.last.value;
    double? rangePct;
    if (first != null && last != null && first > 0) {
      rangePct = (last - first) / first * 100;
    }

    Color pnlColor(double value) =>
        value > 0 ? _upColor : (value < 0 ? _downColor : theme.colorScheme.onSurfaceVariant);

    Widget stat(String label, String value, {Color? color}) {
      return Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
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
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Row(
        children: <Widget>[
          stat('最新市值', _formatMoney(summary.totalMarketValue)),
          stat(
            '今日盈亏',
            _formatSignedMoney(summary.todayPnl),
            color: pnlColor(summary.todayPnl),
          ),
          stat(
            '累计盈亏',
            _formatSignedMoney(summary.totalPnl),
            color: pnlColor(summary.totalPnl),
          ),
          stat(
            '区间涨跌',
            rangePct == null ? '--' : '${rangePct >= 0 ? '+' : ''}${rangePct.toStringAsFixed(2)}%',
            color: rangePct == null ? null : pnlColor(rangePct),
          ),
        ],
      ),
    );
  }

  static String _formatMoney(double value) {
    if (!value.isFinite) {
      return '0.00';
    }
    if (value.abs() >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(2)}亿';
    }
    if (value.abs() >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}万';
    }
    return value.toStringAsFixed(2);
  }

  static String _formatSignedMoney(double value) {
    if (!value.isFinite) {
      return '0.00';
    }
    final sign = value > 0 ? '+' : (value < 0 ? '-' : '');
    final abs = value.abs();
    final text = abs >= 10000 ? '${(abs / 10000).toStringAsFixed(2)}万' : abs.toStringAsFixed(2);
    return '$sign$text';
  }
}

class _SeriesInfoCard extends StatelessWidget {
  const _SeriesInfoCard({
    required this.point,
    required this.previous,
    required this.first,
  });

  final PortfolioPoint point;
  final PortfolioPoint? previous;
  final PortfolioPoint first;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final changePct = previous == null
        ? null
        : portfolioChangePct(point.value, previous!.value);
    final sinceStartPct = first.value > 0
        ? (point.value - first.value) / first.value * 100
        : null;
    final changeColor = (changePct ?? 0) > 0
        ? _upColor
        : (changePct ?? 0) < 0
        ? _downColor
        : theme.colorScheme.onSurfaceVariant;
    final dateText =
        '${point.date.year}-${point.date.month.toString().padLeft(2, '0')}-'
        '${point.date.day.toString().padLeft(2, '0')}';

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
              Text(
                dateText,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatMoney(point.value),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: changeColor,
                ),
              ),
              const Spacer(),
              if (changePct != null)
                Text(
                  '较前一日 ${changePct >= 0 ? '+' : ''}${changePct.toStringAsFixed(2)}%',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: changeColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          if (sinceStartPct != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '较区间起点 ${sinceStartPct >= 0 ? '+' : ''}${sinceStartPct.toStringAsFixed(2)}%',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _formatMoney(double value) {
    if (!value.isFinite) {
      return '0.00';
    }
    if (value.abs() >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(2)}亿';
    }
    if (value.abs() >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}万';
    }
    return value.toStringAsFixed(2);
  }
}

/// Holdings weight breakdown.
class _BuildupSection extends StatelessWidget {
  const _BuildupSection({required this.holdings, required this.quotes});

  final List<Holding> holdings;
  final Map<String, StockQuote> quotes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var total = 0.0;
    final values = <Holding, double>{};
    for (final holding in holdings) {
      final quote = quotes[holding.fullSymbol];
      if (quote != null) {
        final value = holding.marketValue(quote);
        values[holding] = value;
        total += value;
      }
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '持仓构成',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            for (final entry in values.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      flex: 3,
                      child: Text(
                        '${entry.key.name}(${entry.key.code})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: total > 0 ? entry.value / total : 0,
                          minHeight: 8,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 64,
                      child: Text(
                        total > 0
                            ? '${(entry.value / total * 100).toStringAsFixed(1)}%'
                            : '--',
                        textAlign: TextAlign.right,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Area line chart of the portfolio market-value series with tap crosshair.
class _TrendChart extends StatelessWidget {
  const _TrendChart({
    required this.series,
    required this.selectedIndex,
    required this.onBarTap,
  });

  final List<PortfolioPoint> series;
  final int? selectedIndex;
  final ValueChanged<int?> onBarTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final slotWidth = series.length <= 30 ? 14.0 : 8.0;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          // Taps inside the value-axis column are ignored.
          if (details.localPosition.dx >= series.length * slotWidth) {
            return;
          }
          final rawIndex = (details.localPosition.dx / slotWidth).floor();
          final index = rawIndex.clamp(0, series.length - 1);
          onBarTap(index == selectedIndex ? null : index);
        },
        child: CustomPaint(
          // Extra axis width keeps the last data points from overlapping
          // the right-side value labels.
          size: Size(
            series.length * slotWidth + _TrendPainter.axisWidth,
            240,
          ),
          painter: _TrendPainter(
            series: series,
            slotWidth: slotWidth,
            selectedIndex: selectedIndex,
            lineColor: theme.colorScheme.primary,
            gridColor: theme.colorScheme.outlineVariant,
            textColor: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  _TrendPainter({
    required this.series,
    required this.slotWidth,
    required this.selectedIndex,
    required this.lineColor,
    required this.gridColor,
    required this.textColor,
  });

  final List<PortfolioPoint> series;
  final double slotWidth;
  final int? selectedIndex;
  final Color lineColor;
  final Color gridColor;
  final Color textColor;

  static const double axisWidth = 64.0;
  static const double _dateAxisHeight = 18.0;
  static const Color _crosshairColor = Color(0xFF90A4AE);

  @override
  void paint(Canvas canvas, Size size) {
    if (series.isEmpty) {
      return;
    }
    final plotHeight = size.height - _dateAxisHeight;
    final plotRight = size.width - axisWidth;

    var minValue = series.first.value;
    var maxValue = series.first.value;
    for (final point in series) {
      if (point.value < minValue) {
        minValue = point.value;
      }
      if (point.value > maxValue) {
        maxValue = point.value;
      }
    }
    final padding = (maxValue - minValue) * 0.08;
    minValue -= padding;
    maxValue += padding;
    if (maxValue <= minValue) {
      maxValue = minValue + 1;
    }

    double yFor(double value) =>
        plotHeight - (value - minValue) / (maxValue - minValue) * plotHeight;

    // Grid + value labels
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 0.6;
    for (var i = 0; i <= 4; i++) {
      final y = plotHeight * i / 4;
      canvas.drawLine(Offset(0, y), Offset(plotRight, y), gridPaint);
      final value = maxValue - (maxValue - minValue) * i / 4;
      _drawText(
        canvas,
        _formatAxisValue(value),
        Offset(
          plotRight + 6,
          (y - 6).clamp(2.0, plotHeight - 12),
        ),
        textColor,
      );
    }

    // Area + line path
    final path = Path();
    for (var i = 0; i < series.length; i++) {
      final x = i * slotWidth + slotWidth / 2;
      final y = yFor(series[i].value);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final areaPath = Path.from(path)
      ..lineTo((series.length - 1) * slotWidth + slotWidth / 2, plotHeight)
      ..lineTo(slotWidth / 2, plotHeight)
      ..close();
    canvas.drawPath(
      areaPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            lineColor.withValues(alpha: 0.25),
            lineColor.withValues(alpha: 0.02),
          ],
        ).createShader(Rect.fromLTWH(0, 0, size.width, plotHeight)),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );

    // Date axis
    final step = (series.length / 5).ceil().clamp(1, series.length);
    for (var i = 0; i < series.length; i += step) {
      final date = series[i].date;
      _drawText(
        canvas,
        '${date.month}/${date.day}',
        Offset(i * slotWidth + slotWidth / 2 - 14, size.height - 16),
        textColor,
      );
    }

    // Crosshair
    final selected = selectedIndex;
    if (selected != null && selected >= 0 && selected < series.length) {
      final x = selected * slotWidth + slotWidth / 2;
      final y = yFor(series[selected].value);
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, plotHeight),
        Paint()
          ..color = _crosshairColor
          ..strokeWidth = 0.8,
      );
      canvas.drawCircle(Offset(x, y), 4, Paint()..color = lineColor);
      canvas.drawCircle(
        Offset(x, y),
        4,
        Paint()
          ..color = _crosshairColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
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

  String _formatAxisValue(double value) {
    if (value.abs() >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(1)}亿';
    }
    if (value.abs() >= 10000) {
      return '${(value / 10000).toStringAsFixed(1)}万';
    }
    return value.toStringAsFixed(0);
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) {
    return oldDelegate.series != series ||
        oldDelegate.selectedIndex != selectedIndex ||
        oldDelegate.lineColor != lineColor;
  }
}
