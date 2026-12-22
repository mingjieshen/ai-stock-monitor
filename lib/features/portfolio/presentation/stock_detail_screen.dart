import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show llmSettingsRepositoryProvider;
import '../../backtest/presentation/backtest_screen.dart';
import '../../kline_analysis/presentation/kline_analysis_sheet.dart';
import '../../market/domain/market_models.dart';
import '../../market/presentation/market_screen.dart' show marketClientProvider;
import '../../short_term/domain/short_term_signal.dart';
import '../../short_term/domain/signal_backtester.dart';
import '../../short_term/presentation/short_term_signal_card.dart';
import '../../skills/data/analysis_framework.dart';
import '../../skills/domain/analysis_skill.dart';
import '../../skills/presentation/skill_market_screen.dart'
    show skillRepositoryProvider;
import '../../stock_analysis/data/stock_analysis_service.dart';
import '../../stock_analysis/data/stock_news_search_client.dart';
import '../../stock_analysis/domain/stock_deep_analysis.dart';
import '../domain/holding.dart';
import '../domain/kline_bar.dart';
import '../domain/quote.dart';
import 'add_holding_dialog.dart';
import 'kline_chart.dart';
import 'kline_fullscreen_screen.dart';
import 'portfolio_screen.dart' show holdingsProvider, portfolioRepositoryProvider, quoteClientProvider;

/// Per-stock detail screen: real-time quote, daily K-line chart with moving
/// averages, and a two-phase deep AI analysis (factor screening, then
/// per-factor news/policy deep analysis guided by the active skill).
class StockDetailScreen extends ConsumerStatefulWidget {
  const StockDetailScreen({super.key, required this.holding});

  final Holding holding;

  @override
  ConsumerState<StockDetailScreen> createState() => _StockDetailScreenState();
}

enum _AnalysisPhase {
  idle,
  factorAnalyzing,
  factorSearching,
  deepAnalyzing,
  done,
  failed,
}

class _StockDetailScreenState extends ConsumerState<StockDetailScreen> {
  static const List<int> _klinePeriods = <int>[30, 60, 120];

  StockQuote? _quote;
  bool _loadingQuote = false;

  StockMoneyFlow? _moneyFlow;
  bool _loadingMoneyFlow = false;

  List<KlineBar> _bars = const <KlineBar>[];
  int _klineCount = 60;
  bool _loadingKline = false;
  int? _selectedKlineIndex;

  ShortTermSignalResult? _signal;
  bool _loadingSignal = false;

  _AnalysisPhase _phase = _AnalysisPhase.idle;
  String _phaseMessage = '';
  List<StockFactor> _factors = const <StockFactor>[];
  StockDeepAnalysisReport? _report;
  String? _analysisError;
  String _skillName = '';

  @override
  void initState() {
    super.initState();
    _refreshQuote();
    _loadKline(_klineCount);
    _loadMoneyFlow();
    _loadSavedAnalysis();
    _loadSignal();
  }

  /// Fetches one year of daily bars and computes the short-term signal plus
  /// its historical hit rate on this stock.
  Future<void> _loadSignal() async {
    setState(() => _loadingSignal = true);
    final bars = await ref
        .read(quoteClientProvider)
        .fetchDailyKline(widget.holding.fullSymbol, count: 250);
    if (!mounted) {
      return;
    }
    setState(() {
      _signal = computeShortTermSignal(
        bars,
        backtester: const SignalBacktester(),
      );
      _loadingSignal = false;
    });
  }

  /// Restores the last deep-analysis report for this stock (re-analysis
  /// overwrites it).
  Future<void> _loadSavedAnalysis() async {
    final Map<String, Object?>? row;
    try {
      row = await ref
          .read(portfolioRepositoryProvider)
          .getStockAnalysisReport(widget.holding.fullSymbol);
    } catch (error, stackTrace) {
      debugPrint('StockDetailScreen: load saved analysis failed: '
          '$error\n$stackTrace');
      return;
    }
    if (row == null || !mounted) {
      return;
    }
    final content = row['content'] as String? ?? '';
    final report = decodeStockAnalysisReport(
      content,
      symbol: widget.holding.fullSymbol,
      name: widget.holding.name,
    );
    if (report == null || !mounted) {
      return;
    }
    setState(() {
      _report = report;
      _factors = report.factors;
      _skillName = report.skillName;
      _phase = _AnalysisPhase.done;
    });
  }

  Future<void> _loadMoneyFlow() async {
    setState(() => _loadingMoneyFlow = true);
    final flow = await ref
        .read(marketClientProvider)
        .fetchStockMoneyFlow(widget.holding.fullSymbol);
    if (!mounted) {
      return;
    }
    setState(() {
      _moneyFlow = flow;
      _loadingMoneyFlow = false;
    });
  }

  Future<void> _refreshQuote() async {
    setState(() => _loadingQuote = true);
    final quote = await ref
        .read(quoteClientProvider)
        .fetchQuote(widget.holding.fullSymbol);
    if (!mounted) {
      return;
    }
    setState(() {
      _quote = quote;
      _loadingQuote = false;
    });
  }

  Future<void> _loadKline(int count) async {
    setState(() {
      _klineCount = count;
      _loadingKline = true;
      _selectedKlineIndex = null;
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

  void _openKlineFullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => KlineFullscreenScreen(
          holding: widget.holding,
          quote: _quote,
          initialBars: _bars,
          initialCount: _klineCount,
        ),
      ),
    );
  }

  void _openKlineAnalysis() {
    showKlineAnalysisSheet(
      context,
      fullSymbol: widget.holding.fullSymbol,
      name: widget.holding.name,
      code: widget.holding.code,
      bars: _bars,
      quote: _quote,
    );
  }

  Future<void> _openEditDialog() async {
    final saved = await AddHoldingDialog.show(
      context,
      repository: ref.read(portfolioRepositoryProvider),
      quoteClient: ref.read(quoteClientProvider),
      existing: widget.holding,
    );
    if (saved && mounted) {
      await ref.read(holdingsProvider.notifier).reload();
    }
  }

  Future<void> _deleteHolding() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除持仓'),
        content: Text(
          '确定删除 ${widget.holding.name}(${widget.holding.code}) 吗?',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await ref
        .read(portfolioRepositoryProvider)
        .deleteHolding(widget.holding.fullSymbol);
    await ref.read(holdingsProvider.notifier).reload();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  // -------------------------------------------------------------------------
  // Deep AI analysis
  // -------------------------------------------------------------------------

  Future<void> _startDeepAnalysis() async {
    if (_phase == _AnalysisPhase.factorAnalyzing ||
        _phase == _AnalysisPhase.factorSearching ||
        _phase == _AnalysisPhase.deepAnalyzing) {
      return;
    }
    setState(() {
      _phase = _AnalysisPhase.factorAnalyzing;
      _phaseMessage = '准备中…';
      _analysisError = null;
      _report = null;
      _factors = const <StockFactor>[];
    });

    try {
      final settingsRepository = ref.read(llmSettingsRepositoryProvider);
      final provider = await settingsRepository.getActiveProviderConfig();
      final apiKey = await settingsRepository.getApiKey(provider.id);
      if (apiKey == null || apiKey.isEmpty) {
        setState(() {
          _phase = _AnalysisPhase.failed;
          _analysisError = '尚未配置当前大模型的 API Key,'
              '请到「设置」页配置后再开始深度分析。';
        });
        return;
      }

      final skillRepository = ref.read(skillRepositoryProvider);
      final activeSkillId = await skillRepository.getActiveSkillId();
      final AnalysisSkill? activeSkill = activeSkillId.isEmpty
          ? null
          : await skillRepository.getSkillById(activeSkillId);
      final frameworkOverride = await skillRepository.getFrameworkOverride();
      final framework = composeAnalysisSystemPrompt(
        framework: frameworkOverride.isEmpty
            ? defaultAnalysisFramework
            : frameworkOverride,
        skill: activeSkill,
      );
      _skillName = activeSkill?.name ?? '';

      final client = OpenAiCompatibleClient();
      final service = StockAnalysisService(client: client);
      final newsClient = StockNewsSearchClient();
      final holding = widget.holding;

      // Phase 1: factor screening.
      setState(() {
        _phase = _AnalysisPhase.factorAnalyzing;
        _phaseMessage = '第 1 步:梳理影响 ${holding.name} 的核心因素…';
      });
      final quote = _quote ?? await _refreshQuoteSilently();
      final bars = _bars.isNotEmpty
          ? _bars
          : await ref
                .read(quoteClientProvider)
                .fetchDailyKline(holding.fullSymbol, count: 120);
      final stockNews = await newsClient.searchNews(
        '${holding.name} ${holding.code}',
        pageSize: 12,
      );
      final factors = await service.runFactorAnalysis(
        provider: provider,
        apiKey: apiKey,
        framework: framework,
        holding: holding,
        quote: quote,
        bars: bars,
        news: stockNews,
      );
      if (!mounted) {
        return;
      }
      if (factors.isEmpty) {
        setState(() {
          _phase = _AnalysisPhase.failed;
          _analysisError = '因素梳理失败:大模型未能返回有效结果,'
              '请检查模型配置后重试。';
        });
        return;
      }
      setState(() {
        _factors = factors;
        _phase = _AnalysisPhase.factorSearching;
        _phaseMessage = '第 2 步:针对关键因素检索新闻与政策…';
      });

      // Phase 2: search news per factor, then deep analysis.
      final topFactors =
          factors.take(5).toList();
      final factorNews = <String, List<StockNewsItem>>{};
      final searchTasks = <Future<List<StockNewsItem>>>[
        for (final factor in topFactors)
          newsClient.searchNews(
            '${holding.name} ${factor.name}',
            pageSize: 6,
          ),
        for (final factor in topFactors)
          newsClient.searchNews(
            '${holding.code} ${factor.name}',
            pageSize: 6,
          ),
      ];
      final results = await Future.wait(searchTasks);
      final seenTitles = <String>{};
      for (var i = 0; i < topFactors.length; i++) {
        final merged = <StockNewsItem>[];
        for (final batch in <List<StockNewsItem>>[
          results[i],
          results[i + topFactors.length],
        ]) {
          for (final item in batch) {
            if (seenTitles.add(item.title) && merged.length < 8) {
              merged.add(item);
            }
          }
        }
        factorNews[topFactors[i].name] = merged;
      }

      setState(() {
        _phase = _AnalysisPhase.deepAnalyzing;
        _phaseMessage = '第 3 步:结合新闻与政策逐因素深度分析…';
      });
      final report = await service.runDeepAnalysis(
        provider: provider,
        apiKey: apiKey,
        framework: framework,
        holding: holding,
        quote: quote,
        bars: bars,
        factors: factors,
        factorNews: factorNews,
        skillName: _skillName,
      );
      if (!mounted) {
        return;
      }
      // Persist so the result survives leaving/reopening the page; the next
      // analysis overwrites it.
      try {
        await ref.read(portfolioRepositoryProvider).upsertStockAnalysisReport(
          fullSymbol: holding.fullSymbol,
          name: holding.name,
          content: encodeStockAnalysisReport(report),
          modelUsed: report.modelUsed,
          skillName: report.skillName,
          generatedAt: report.generatedAt,
        );
      } catch (error, stackTrace) {
        debugPrint('StockDetailScreen: save analysis failed: '
            '$error\n$stackTrace');
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _report = report;
        _phase = _AnalysisPhase.done;
        _phaseMessage = '';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _phase = _AnalysisPhase.failed;
        _analysisError = '深度分析失败:$error';
      });
    }
  }

  Future<StockQuote?> _refreshQuoteSilently() async {
    try {
      final quote = await ref
          .read(quoteClientProvider)
          .fetchQuote(widget.holding.fullSymbol);
      if (mounted && quote != null) {
        setState(() => _quote = quote);
      }
      return quote;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final holding = widget.holding;

    return Scaffold(
      appBar: AppBar(
        title: Text('${holding.name} (${holding.code})'),
        actions: <Widget>[
          IconButton(
            tooltip: '编辑',
            onPressed: _openEditDialog,
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: '删除',
            onPressed: _deleteHolding,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await _refreshQuote();
          await _loadKline(_klineCount);
          await _loadSignal();
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: <Widget>[
            _QuoteCard(
              quote: _quote,
              loading: _loadingQuote,
              holding: holding,
            ),
            _MoneyFlowCard(
              flow: _moneyFlow,
              loading: _loadingMoneyFlow,
            ),
            _buildKlineSection(theme),
            _buildSignalSection(),
            _buildBacktestSection(theme),
            _buildAnalysisSection(theme),
          ],
        ),
      ),
    );
  }

  /// Short-term signal card: technical signal, support/resistance levels and
  /// the stock's own historical hit rate for that signal.
  Widget _buildSignalSection() {
    if (_loadingSignal) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: ShortTermSignalLoadingCard(),
      );
    }
    final signal = _signal;
    if (signal == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: ShortTermSignalUnavailableCard(),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: ShortTermSignalCard(result: signal),
    );
  }

  Widget _buildBacktestSection(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.query_stats, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text(
                  '策略回测实验室',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '用一句话描述买卖策略(如「5日线上穿20日线买入,下穿卖出」),'
              'AI 翻译成规则后在真实历史 K 线上回测,对比「买入不动」与沪深300。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BacktestScreen(holding: widget.holding),
                    ),
                  );
                },
                icon: const Icon(Icons.science_outlined),
                label: const Text('进入回测实验室'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKlineSection(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Text(
                        '日K线(前复权)',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: '小白看K线',
                        visualDensity: VisualDensity.compact,
                        onPressed: _bars.isEmpty ? null : _openKlineAnalysis,
                        icon: const Icon(Icons.lightbulb_outline),
                      ),
                      IconButton(
                        tooltip: '全屏查看',
                        visualDensity: VisualDensity.compact,
                        onPressed: _bars.isEmpty ? null : _openKlineFullscreen,
                        icon: const Icon(Icons.fullscreen),
                      ),
                    ],
                  ),
                  // Period chips wrap onto their own line(s) instead of
                  // sharing the title row, which overflowed on narrow
                  // screens (e.g. RIGHT OVERFLOWED BY 12 PIXELS).
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: <Widget>[
                      for (final period in _klinePeriods)
                        ChoiceChip(
                          label: Text('$period日'),
                          selected: _klineCount == period,
                          onSelected: (_) => _loadKline(period),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (_selectedKlineIndex != null &&
                _selectedKlineIndex! < _bars.length)
              KlineBarInfoCard(
                bar: _bars[_selectedKlineIndex!],
                previous: _selectedKlineIndex! > 0
                    ? _bars[_selectedKlineIndex! - 1]
                    : null,
              ),
            SizedBox(
              height: 400,
              child: _loadingKline
                  ? const Center(child: CircularProgressIndicator())
                  : _bars.isEmpty
                  ? const Center(child: Text('暂无 K 线数据'))
                  : KlineChart(
                      bars: _bars,
                      selectedIndex: _selectedKlineIndex,
                      onBarTap: (index) =>
                          setState(() => _selectedKlineIndex = index),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Text(
                '点击 K 线查看当日开/高/低/收,再次点击取消',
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

  Widget _buildAnalysisSection(ThemeData theme) {
    final report = _report;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: <Widget>[
              Icon(Icons.auto_awesome, size: 20, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Text(
                '深度 AI 分析',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            '先梳理影响该股的因素,再结合检索到的新闻与政策逐因素深度分析,'
            '并应用当前启用的分析技能${_skillName.isEmpty ? '' : '( $_skillName )'}。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: FilledButton.icon(
            onPressed: _phase == _AnalysisPhase.factorAnalyzing ||
                    _phase == _AnalysisPhase.factorSearching ||
                    _phase == _AnalysisPhase.deepAnalyzing
                ? null
                : _startDeepAnalysis,
            icon: const Icon(Icons.play_arrow),
            label: Text(
              _phase == _AnalysisPhase.factorAnalyzing ||
                      _phase == _AnalysisPhase.factorSearching ||
                      _phase == _AnalysisPhase.deepAnalyzing
                  ? _phaseMessage
                  : (report == null ? '开始深度 AI 分析' : '重新分析'),
            ),
          ),
        ),
        if (_phase == _AnalysisPhase.factorAnalyzing ||
            _phase == _AnalysisPhase.factorSearching ||
            _phase == _AnalysisPhase.deepAnalyzing)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              children: <Widget>[
                LinearProgressIndicator(
                  value: _phase == _AnalysisPhase.factorAnalyzing
                      ? 0.25
                      : _phase == _AnalysisPhase.factorSearching
                      ? 0.55
                      : 0.85,
                ),
                const SizedBox(height: 8),
                Text(
                  _phaseMessage,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        if (_analysisError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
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
                        _analysisError!,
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
        if (_factors.isNotEmpty)
          _FactorListSection(
            factors: _factors,
            showProgress: _phase == _AnalysisPhase.factorSearching ||
                _phase == _AnalysisPhase.deepAnalyzing,
          ),
        if (report != null) _AnalysisReportSection(report: report),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Sub-widgets
// ---------------------------------------------------------------------------

/// Per-stock main-force money flow card (Sina data source).
class _MoneyFlowCard extends StatelessWidget {
  const _MoneyFlowCard({required this.flow, required this.loading});

  final StockMoneyFlow? flow;
  final bool loading;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final flow = this.flow;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '主力资金',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            if (loading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (flow == null)
              Text(
                '暂无资金流数据',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '主力净流入',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          '${flow.mainNet >= 0 ? '+' : ''}'
                          '${_formatAmount(flow.mainNet)}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: flow.mainNet >= 0 ? _upColor : _downColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '净占比',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          '${flow.mainNetRatio >= 0 ? '+' : ''}'
                          '${flow.mainNetRatio.toStringAsFixed(2)}%',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: flow.mainNetRatio >= 0
                                ? _upColor
                                : _downColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '主力罗盘度',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          flow.mainDegree.toStringAsFixed(1),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '连续流入',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          '${flow.consecutiveInflowDays} 天',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${flow.date} · 全部净流入 ${_formatAmount(flow.netAmount)}'
                ' · 换手率 ${flow.turnoverRate.toStringAsFixed(2)}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _formatAmount(double value) {
    if (!value.isFinite || value == 0) {
      return '--';
    }
    if (value.abs() >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(2)}亿';
    }
    if (value.abs() >= 10000) {
      return '${(value / 10000).toStringAsFixed(0)}万';
    }
    return value.toStringAsFixed(0);
  }
}

class _QuoteCard extends StatelessWidget {
  const _QuoteCard({
    required this.quote,
    required this.loading,
    required this.holding,
  });

  final StockQuote? quote;
  final bool loading;
  final Holding holding;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quote = this.quote;

    if (quote == null) {
      return Card(
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: loading
                ? const CircularProgressIndicator()
                : const Text('暂无行情数据'),
          ),
        ),
      );
    }

    final changeColor = quote.changePercent > 0
        ? _upColor
        : quote.changePercent < 0
        ? _downColor
        : theme.colorScheme.onSurfaceVariant;
    final price = quote.currentPrice;

    double? distanceToLimitUp;
    double? distanceToLimitDown;
    if (quote.limitUpPrice != null && price > 0) {
      distanceToLimitUp = (quote.limitUpPrice! - price) / price * 100;
    }
    if (quote.limitDownPrice != null && price > 0) {
      distanceToLimitDown = (quote.limitDownPrice! - price) / price * 100;
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  price.toStringAsFixed(2),
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: changeColor,
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${quote.changePercent >= 0 ? '+' : ''}'
                    '${quote.changePercent.toStringAsFixed(2)}%',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: changeColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Spacer(),
                if (quote.iopvPremiumRate != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '折溢价 ${quote.iopvPremiumRate!.toStringAsFixed(2)}%',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                _statChip(theme, '今开', _money(quote.openPrice)),
                _statChip(theme, '昨收', _money(quote.prevClose)),
                _statChip(theme, '最高', _money(quote.highPrice)),
                _statChip(theme, '最低', _money(quote.lowPrice)),
                _statChip(
                  theme,
                  '振幅',
                  quote.amplitude == null
                      ? '--'
                      : '${quote.amplitude!.toStringAsFixed(2)}%',
                ),
                _statChip(
                  theme,
                  '成交量',
                  quote.volume == null
                      ? '--'
                      : '${_formatLots(quote.volume!)}手',
                ),
                _statChip(
                  theme,
                  '成交额',
                  quote.amount == null
                      ? '--'
                      : '${_formatWan(quote.amount!)}万',
                ),
                _statChip(
                  theme,
                  '换手率',
                  quote.turnoverRate == null
                      ? '--'
                      : '${quote.turnoverRate!.toStringAsFixed(2)}%',
                ),
                _statChip(
                  theme,
                  '量比',
                  quote.volumeRatio == null
                      ? '--'
                      : quote.volumeRatio!.toStringAsFixed(2),
                ),
                _statChip(
                  theme,
                  '市盈率TTM',
                  quote.peTtm == null
                      ? '--'
                      : quote.peTtm!.toStringAsFixed(2),
                ),
                _statChip(
                  theme,
                  '总市值',
                  quote.marketCap == null
                      ? '--'
                      : '${_formatWan(quote.marketCap!)}亿',
                ),
                _statChip(
                  theme,
                  '涨停价',
                  quote.limitUpPrice == null
                      ? '--'
                      : _money(quote.limitUpPrice!),
                ),
                _statChip(
                  theme,
                  '跌停价',
                  quote.limitDownPrice == null
                      ? '--'
                      : _money(quote.limitDownPrice!),
                ),
                _statChip(
                  theme,
                  '距涨停',
                  distanceToLimitUp == null
                      ? '--'
                      : '${distanceToLimitUp.toStringAsFixed(2)}%',
                ),
                _statChip(
                  theme,
                  '距跌停',
                  distanceToLimitDown == null
                      ? '--'
                      : '${distanceToLimitDown.toStringAsFixed(2)}%',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statChip(ThemeData theme, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '$label $value',
        style: theme.textTheme.bodySmall,
      ),
    );
  }

  static String _money(double? value) {
    if (value == null || !value.isFinite) {
      return '--';
    }
    return value.toStringAsFixed(2);
  }

  static String _formatLots(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}万';
    }
    return value.toStringAsFixed(0);
  }

  static String _formatWan(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}亿';
    }
    return value.toStringAsFixed(2);
  }
}

class _FactorListSection extends StatelessWidget {
  const _FactorListSection({
    required this.factors,
    required this.showProgress,
  });

  final List<StockFactor> factors;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  '影响因素梳理(${factors.length})',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                if (showProgress)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            for (final factor in factors)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: 64,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          factor.category.label,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  factor.name,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                '重要性 ${'★' * factor.importance}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ],
                          ),
                          if (factor.description.isNotEmpty)
                            Text(
                              factor.description,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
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

class _AnalysisReportSection extends StatelessWidget {
  const _AnalysisReportSection({required this.report});

  final StockDeepAnalysisReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Card(
          margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      '综合研判',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    _RiskBadge(score: report.riskScore, level: report.riskLevel),
                  ],
                ),
                const SizedBox(height: 8),
                if (report.actionAdvice.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      '操作建议:${report.actionAdvice}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                Text(
                  report.conclusion,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  '模型:${report.modelUsed}'
                  '${report.skillName.isEmpty ? '' : ' · 技能:${report.skillName}'}'
                  ' · ${_timeFormat.format(report.generatedAt)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        for (final analysis in report.factorAnalyses)
          _FactorAnalysisCard(analysis: analysis),
      ],
    );
  }

  static final DateFormat _timeFormat = DateFormat('MM-dd HH:mm');
}

class _FactorAnalysisCard extends StatelessWidget {
  const _FactorAnalysisCard({required this.analysis});

  final FactorAnalysis analysis;

  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final directionColor = analysis.direction == '利好'
        ? _upColor
        : analysis.direction == '利空'
        ? _downColor
        : theme.colorScheme.onSurfaceVariant;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '${analysis.factor.category.label} · ${analysis.factor.name}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: directionColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    analysis.direction,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: directionColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (analysis.evidence.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              for (final title in analysis.evidence)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.article_outlined,
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          title,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (analysis.analysis.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(analysis.analysis, style: theme.textTheme.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}

class _RiskBadge extends StatelessWidget {
  const _RiskBadge({required this.score, required this.level});

  final int score;
  final String level;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Color color;
    if (score < 0) {
      color = theme.colorScheme.onSurfaceVariant;
    } else if (score < 30) {
      color = const Color(0xFF43A047);
    } else if (score < 60) {
      color = const Color(0xFFFB8C00);
    } else {
      color = const Color(0xFFE53935);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        score < 0 ? level : '$level · $score 分',
        style: theme.textTheme.labelMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
