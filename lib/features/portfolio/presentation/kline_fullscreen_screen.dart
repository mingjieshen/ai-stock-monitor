import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../kline_analysis/presentation/kline_analysis_sheet.dart';
import '../domain/holding.dart';
import '../domain/kline_bar.dart';
import '../domain/quote.dart';
import 'kline_chart.dart';
import 'portfolio_screen.dart' show quoteClientProvider;

/// Fullscreen (landscape) K-line view with a richer quote header, date axis
/// and tap-to-inspect crosshair.
///
/// On mobile the screen rotates to landscape and hides the system bars;
/// both are no-ops on desktop platforms.
class KlineFullscreenScreen extends ConsumerStatefulWidget {
  const KlineFullscreenScreen({
    super.key,
    required this.holding,
    required this.quote,
    required this.initialBars,
    required this.initialCount,
  });

  final Holding holding;
  final StockQuote? quote;
  final List<KlineBar> initialBars;
  final int initialCount;

  @override
  ConsumerState<KlineFullscreenScreen> createState() =>
      _KlineFullscreenScreenState();
}

class _KlineFullscreenScreenState extends ConsumerState<KlineFullscreenScreen> {
  static const List<int> _klinePeriods = <int>[30, 60, 120];

  late List<KlineBar> _bars;
  late int _klineCount;
  bool _loadingKline = false;
  int? _selectedIndex;

  @override
  void initState() {
    super.initState();
    _bars = widget.initialBars;
    _klineCount = widget.initialCount;
    _enterFullscreen();
  }

  Future<void> _enterFullscreen() async {
    try {
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (error) {
      debugPrint('KlineFullscreenScreen: fullscreen setup failed: $error');
    }
  }

  Future<void> _exitFullscreen() async {
    try {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (error) {
      debugPrint('KlineFullscreenScreen: fullscreen teardown failed: $error');
    }
  }

  @override
  void dispose() {
    unawaited(_exitFullscreen());
    super.dispose();
  }

  Future<void> _loadKline(int count) async {
    setState(() {
      _klineCount = count;
      _loadingKline = true;
      _selectedIndex = null;
    });
    final bars = await ref
        .read(quoteClientProvider)
        .fetchDailyKline(widget.holding.fullSymbol, count: count);
    if (!mounted) {
      return;
    }
    setState(() {
      _bars = bars;
      _loadingKline = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quote = widget.quote;
    final holding = widget.holding;
    final selected = _selectedIndex;

    return Scaffold(
      appBar: AppBar(
        title: Text('${holding.name}(${holding.code}) · 日K线'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '小白看K线',
            onPressed: _bars.isEmpty
                ? null
                : () => showKlineAnalysisSheet(
                      context,
                      fullSymbol: holding.fullSymbol,
                      name: holding.name,
                      code: holding.code,
                      bars: _bars,
                      quote: widget.quote,
                    ),
            icon: const Icon(Icons.lightbulb_outline),
          ),
          for (final period in _klinePeriods)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('$period日'),
                selected: _klineCount == period,
                onSelected: (_) => _loadKline(period),
                visualDensity: VisualDensity.compact,
              ),
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          _QuoteStrip(quote: quote, holding: holding),
          if (selected != null && selected < _bars.length)
            KlineBarInfoCard(
              bar: _bars[selected],
              previous: selected > 0 ? _bars[selected - 1] : null,
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: _loadingKline
                  ? const Center(child: CircularProgressIndicator())
                  : _bars.isEmpty
                  ? const Center(child: Text('暂无 K 线数据'))
                  : KlineChart(
                      bars: _bars,
                      showDateAxis: true,
                      height: 420,
                      candleSlotWidth: 10,
                      selectedIndex: selected,
                      onBarTap: (index) =>
                          setState(() => _selectedIndex = index),
                    ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(
              selected == null
                  ? '点击任意 K 线查看当日开/高/低/收与涨跌幅,再次点击取消'
                  : '已选中 ${_bars[selected].date.year}-'
                      '${_bars[selected].date.month}/${_bars[selected].date.day},'
                      '再次点击取消选择',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact quote strip shown above the fullscreen chart.
class _QuoteStrip extends StatelessWidget {
  const _QuoteStrip({required this.quote, required this.holding});

  final StockQuote? quote;
  final Holding holding;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quote = this.quote;
    if (quote == null) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Text(
          '暂无实时行情',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final changeColor = quote.changePercent > 0
        ? _upColor
        : quote.changePercent < 0
        ? _downColor
        : theme.colorScheme.onSurfaceVariant;

    Widget chip(String label, String value, {Color? color}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          '$label $value',
          style: theme.textTheme.bodySmall?.copyWith(color: color),
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      color: theme.colorScheme.surfaceContainerHighest,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            Text(
              '${quote.currentPrice.toStringAsFixed(2)} '
              '${quote.changePercent >= 0 ? '+' : ''}'
              '${quote.changePercent.toStringAsFixed(2)}%',
              style: theme.textTheme.titleMedium?.copyWith(
                color: changeColor,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 12),
            chip('今开', quote.openPrice.toStringAsFixed(2)),
            const SizedBox(width: 6),
            chip('最高', quote.highPrice.toStringAsFixed(2)),
            const SizedBox(width: 6),
            chip('最低', quote.lowPrice.toStringAsFixed(2)),
            const SizedBox(width: 6),
            chip(
              '振幅',
              quote.amplitude == null
                  ? '--'
                  : '${quote.amplitude!.toStringAsFixed(2)}%',
            ),
            const SizedBox(width: 6),
            chip(
              '成交量',
              quote.volume == null ? '--' : '${_formatLots(quote.volume!)}手',
            ),
            const SizedBox(width: 6),
            chip(
              '成交额',
              quote.amount == null ? '--' : '${quote.amount!.toStringAsFixed(0)}万',
            ),
            const SizedBox(width: 6),
            chip(
              '换手',
              quote.turnoverRate == null
                  ? '--'
                  : '${quote.turnoverRate!.toStringAsFixed(2)}%',
            ),
            const SizedBox(width: 6),
            chip(
              '量比',
              quote.volumeRatio == null
                  ? '--'
                  : quote.volumeRatio!.toStringAsFixed(2),
            ),
            const SizedBox(width: 6),
            chip(
              '涨停',
              quote.limitUpPrice == null
                  ? '--'
                  : quote.limitUpPrice!.toStringAsFixed(2),
            ),
            const SizedBox(width: 6),
            chip(
              '跌停',
              quote.limitDownPrice == null
                  ? '--'
                  : quote.limitDownPrice!.toStringAsFixed(2),
            ),
          ],
        ),
      ),
    );
  }

  static String _formatLots(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}万';
    }
    return value.toStringAsFixed(0);
  }
}
