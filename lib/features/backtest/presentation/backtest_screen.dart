import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart';
import '../../../core/widgets/multi_line_chart.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show llmSettingsRepositoryProvider;
import '../../portfolio/domain/holding.dart';
import '../../portfolio/presentation/portfolio_screen.dart' show quoteClientProvider;
import '../data/backtest_ai_translator.dart';
import '../data/backtest_repository.dart';
import '../domain/backtest_engine.dart';
import '../domain/backtest_strategy.dart';

/// Repository for backtest history; wired like the other feature repositories.
final backtestRepositoryProvider = Provider<BacktestRepository>((ref) {
  return BacktestRepository(AppDatabase());
});

/// Natural-language strategy backtest lab for one stock.
///
/// The user either describes a strategy in Chinese (translated to technical
/// rules by the configured LLM) or picks a built-in preset, and the local
/// engine replays it over real 前复权 daily bars, comparing against
/// buy-and-hold and the 沪深300 index.
class BacktestScreen extends ConsumerStatefulWidget {
  const BacktestScreen({super.key, required this.holding});

  final Holding holding;

  @override
  ConsumerState<BacktestScreen> createState() => _BacktestScreenState();
}

class _BacktestScreenState extends ConsumerState<BacktestScreen> {
  static const List<int> _yearOptions = <int>[1, 2, 3, 5];
  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  final TextEditingController _strategyController = TextEditingController();
  int _years = 2;
  bool _running = false;
  String? _error;

  BacktestRunData? _runData;
  String _runDescription = '';
  String _runModelUsed = '';

  List<Map<String, Object?>> _history = const <Map<String, Object?>>[];

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _strategyController.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    try {
      final rows = await ref
          .read(backtestRepositoryProvider)
          .getBacktestReports(widget.holding.fullSymbol, limit: 20);
      if (!mounted) {
        return;
      }
      setState(() => _history = rows);
    } catch (error, stackTrace) {
      debugPrint('BacktestScreen: load history failed: $error\n$stackTrace');
    }
  }

  void _applyPreset(String description) {
    setState(() {
      _strategyController.text = description;
      _error = null;
    });
  }

  Future<void> _run() async {
    if (_running) {
      return;
    }
    final text = _strategyController.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请先描述你的策略,或点击一个预设策略');
      return;
    }
    setState(() {
      _running = true;
      _error = null;
    });

    final holding = widget.holding;
    final count = _years * 250;
    try {
      final quoteClient = ref.read(quoteClientProvider);
      final klineFuture = quoteClient.fetchDailyKline(
        holding.fullSymbol,
        count: count,
      );
      final benchmarkFuture = quoteClient.fetchDailyKline(
        'sh000300',
        count: count,
      );
      final bars = await klineFuture;
      final benchmarkBars = await benchmarkFuture;
      if (bars.isEmpty) {
        setState(() {
          _running = false;
          _error = 'K 线数据获取失败,请检查网络后重试';
        });
        return;
      }

      // Preset descriptions run directly; anything else goes through the LLM
      // translator.
      var strategy = BacktestStrategy.presetByDescription(text);
      var modelUsed = '';
      if (strategy == null) {
        final settingsRepository = ref.read(llmSettingsRepositoryProvider);
        final provider = await settingsRepository.getActiveProviderConfig();
        final apiKey = await settingsRepository.getApiKey(provider.id);
        if (apiKey == null || apiKey.trim().isEmpty) {
          setState(() {
            _running = false;
            _error = '自然语言策略需要 AI 翻译:请先在「设置」页配置 API Key,'
                '或直接选择下方预设策略';
          });
          return;
        }
        final translated = await BacktestAiTranslator().translate(
          provider: provider,
          apiKey: apiKey.trim(),
          name: holding.name,
          code: holding.code,
          strategyText: text,
          years: _years,
        );
        if (translated.strategy == null) {
          setState(() {
            _running = false;
            _error = translated.error ?? '策略翻译失败';
          });
          return;
        }
        strategy = translated.strategy!;
        modelUsed = provider.modelName;
      }

      final result = BacktestEngine.run(bars: bars, strategy: strategy);
      if (!result.success) {
        setState(() {
          _running = false;
          _error = result.error ?? '回测失败';
        });
        return;
      }

      final benchmark = <EquityPoint>[
        for (final bar in benchmarkBars)
          EquityPoint(date: bar.date, value: bar.close),
      ];
      final runData = BacktestRunData(result: result, benchmark: benchmark);

      // Persist for the history section.
      try {
        await ref.read(backtestRepositoryProvider).insertBacktestReport(
          fullSymbol: holding.fullSymbol,
          name: holding.name,
          strategyText: text,
          strategyJson: jsonEncode(strategy.toJson()),
          resultJson: BacktestRunData.encode(result, benchmark),
          modelUsed: modelUsed.isEmpty ? null : modelUsed,
        );
        await _loadHistory();
      } catch (error, stackTrace) {
        debugPrint('BacktestScreen: save report failed: '
            '$error\n$stackTrace');
      }

      if (!mounted) {
        return;
      }
      setState(() {
        _running = false;
        _runData = runData;
        _runDescription = strategy!.describe();
        _runModelUsed = modelUsed;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _running = false;
        _error = '回测失败:$error';
      });
    }
  }

  void _openHistoryItem(Map<String, Object?> row) {
    final resultJson = row['result_json'] as String? ?? '';
    final runData = BacktestRunData.decode(resultJson);
    if (runData == null) {
      setState(() => _error = '历史记录数据损坏,无法打开');
      return;
    }
    setState(() {
      _runData = runData;
      _runDescription = row['strategy_text'] as String? ?? '';
      _runModelUsed = row['model_used'] as String? ?? '';
      _strategyController.text = _runDescription;
      _error = null;
    });
  }

  Future<void> _deleteHistoryItem(Map<String, Object?> row) async {
    final id = (row['id'] as num?)?.toInt();
    if (id == null) {
      return;
    }
    await ref.read(backtestRepositoryProvider).deleteBacktestReport(id);
    await _loadHistory();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('策略回测 · ${widget.holding.name}'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 32),
        children: <Widget>[
          _buildInputCard(theme),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Card(
                color: theme.colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.error_outline,
                        color: theme.colorScheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_runData != null) ...<Widget>[
            _buildResultSection(theme, _runData!),
            const SizedBox(height: 8),
          ],
          _buildHistorySection(theme),
        ],
      ),
    );
  }

  Widget _buildInputCard(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.only(top: 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '一句话策略回测',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '用一句话描述买卖策略,AI 会翻译成规则并在真实历史 K 线上回测;'
              '也可直接选用预设策略(无需 AI)。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _strategyController,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: '例如:RSI 低于 25 时买入,高于 60 时卖出,回测 3 年',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final description in BacktestStrategy.presetDescriptions)
                  ActionChip(
                    label: Text(description),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _applyPreset(description),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Text('回测周期', style: theme.textTheme.bodyMedium),
                const SizedBox(width: 10),
                for (final years in _yearOptions)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text('$years年'),
                      selected: _years == years,
                      onSelected: (_) => setState(() => _years = years),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _running ? null : _run,
                icon: _running
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: Text(_running ? '回测中(含 AI 翻译,请稍候)…' : '开始回测'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultSection(ThemeData theme, BacktestRunData runData) {
    final result = runData.result;
    final metrics = result.metrics;
    if (!result.success || metrics == null) {
      return Card(
        margin: const EdgeInsets.only(top: 8),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text(result.error ?? '回测失败'),
        ),
      );
    }

    // Benchmark return over the strategy's simulation window.
    double benchmarkReturnPct = 0;
    final equityFirst = result.equity.first.date;
    final equityLast = result.equity.last.date;
    final window = <EquityPoint>[
      for (final p in runData.benchmark)
        if (!p.date.isBefore(equityFirst) && !p.date.isAfter(equityLast)) p,
    ];
    if (window.length >= 2 && window.first.value > 0) {
      benchmarkReturnPct =
          (window.last.value / window.first.value - 1) * 100;
    }

    final totalReturn = metrics.totalReturnPct;
    final returnColor = totalReturn >= 0 ? _upColor : _downColor;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Card(
          margin: const EdgeInsets.only(top: 8),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '回测结果',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (_runModelUsed.isNotEmpty)
                      Text(
                        'AI:$_runModelUsed',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _runDescription,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Text(
                      '${totalReturn >= 0 ? '+' : ''}'
                      '${totalReturn.toStringAsFixed(2)}%',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: returnColor,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '总收益率(初始 ${_formatMoney(result.initialCash)})',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    _metricChip(
                      theme,
                      '年化收益',
                      '${_signed(metrics.annualizedReturnPct)}%',
                      metrics.annualizedReturnPct >= 0 ? _upColor : _downColor,
                    ),
                    _metricChip(
                      theme,
                      '最大回撤',
                      '${metrics.maxDrawdownPct.toStringAsFixed(2)}%',
                      theme.colorScheme.onSurface,
                    ),
                    _metricChip(
                      theme,
                      '交易次数',
                      '${metrics.tradeCount}',
                      theme.colorScheme.onSurface,
                    ),
                    _metricChip(
                      theme,
                      '胜率',
                      '${metrics.winRatePct.toStringAsFixed(1)}%',
                      theme.colorScheme.onSurface,
                    ),
                    _metricChip(
                      theme,
                      '平均持仓',
                      '${metrics.avgHoldDays.toStringAsFixed(1)}天',
                      theme.colorScheme.onSurface,
                    ),
                    _metricChip(
                      theme,
                      '买入持有',
                      '${_signed(metrics.buyHoldReturnPct)}%',
                      metrics.buyHoldReturnPct >= 0 ? _upColor : _downColor,
                    ),
                    _metricChip(
                      theme,
                      '超额(对买入持有)',
                      '${_signed(metrics.excessVsBuyHoldPct)}%',
                      metrics.excessVsBuyHoldPct >= 0 ? _upColor : _downColor,
                    ),
                    _metricChip(
                      theme,
                      '沪深300同期',
                      '${_signed(benchmarkReturnPct)}%',
                      benchmarkReturnPct >= 0 ? _upColor : _downColor,
                    ),
                    _metricChip(
                      theme,
                      '超额(对沪深300)',
                      '${_signed(totalReturn - benchmarkReturnPct)}%',
                      totalReturn - benchmarkReturnPct >= 0 ? _upColor : _downColor,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Card(
          margin: const EdgeInsets.only(top: 8),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '资金曲线(归一化,起点=100)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                MultiLineChart(
                  series: <LineSeries>[
                    LineSeries(
                      label: '本策略',
                      color: theme.colorScheme.primary,
                      points: _toLinePoints(result.equity),
                    ),
                    LineSeries(
                      label: '买入持有',
                      color: const Color(0xFFFB8C00),
                      points: _toLinePoints(result.buyHold),
                    ),
                    if (runData.benchmark.length >= 2)
                      LineSeries(
                        label: '沪深300',
                        color: const Color(0xFF78909C),
                        points: _toLinePoints(runData.benchmark),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (result.trades.isNotEmpty)
          Card(
            margin: const EdgeInsets.only(top: 8),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '交易明细(最近 ${result.trades.length > 12 ? 12 : result.trades.length} 笔)',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final trade in result.trades.reversed.take(12))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: <Widget>[
                          SizedBox(
                            width: 76,
                            child: Text(
                              _dateLabel(trade.date),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: (trade.isBuy ? _upColor : _downColor)
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              trade.isBuy ? '买入' : '卖出',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: trade.isBuy ? _upColor : _downColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${trade.price.toStringAsFixed(2)} 元 × '
                              '${trade.shares} 股',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          Text(
                            trade.pnl == null
                                ? '费用 ${trade.fee.toStringAsFixed(2)}'
                                : '盈亏 ${_signed(trade.pnl!)} 元',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: trade.pnl == null
                                  ? theme.colorScheme.onSurfaceVariant
                                  : trade.pnl! >= 0
                                  ? _upColor
                                  : _downColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildHistorySection(ThemeData theme) {
    if (_history.isEmpty) {
      return const SizedBox.shrink();
    }
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '历史回测(${_history.length})',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '点击可回看完整结果;结果保存在本机',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            for (final row in _history)
              ListTile(
                contentPadding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                leading: const Icon(Icons.history),
                title: Text(
                  row['strategy_text'] as String? ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  _formatHistorySubtitle(row),
                  style: theme.textTheme.labelSmall,
                ),
                trailing: IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () => _deleteHistoryItem(row),
                ),
                onTap: () => _openHistoryItem(row),
              ),
          ],
        ),
      ),
    );
  }

  String _formatHistorySubtitle(Map<String, Object?> row) {
    final generatedAt =
        (row['generated_at'] as num?)?.toInt() ?? 0;
    final date = DateTime.fromMillisecondsSinceEpoch(generatedAt);
    var subtitle = '${date.year}-${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')} '
        '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
    final model = row['model_used'] as String?;
    if (model != null && model.isNotEmpty) {
      subtitle += ' · $model';
    }
    return subtitle;
  }

  Widget _metricChip(ThemeData theme, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text.rich(
        TextSpan(
          children: <InlineSpan>[
            TextSpan(
              text: '$label ',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            TextSpan(
              text: value,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static List<LinePoint> _toLinePoints(List<EquityPoint> points) =>
      <LinePoint>[
        for (final point in points)
          LinePoint(date: point.date, value: point.value),
      ];

  static String _signed(double value) =>
      '${value >= 0 ? '+' : ''}${value.toStringAsFixed(2)}';

  static String _formatMoney(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(1)}万';
    }
    return value.toStringAsFixed(0);
  }

  static String _dateLabel(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}
