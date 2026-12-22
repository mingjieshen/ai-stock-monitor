import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart';
import '../../../core/utils/trading_hours_checker.dart';
import '../../monitor/domain/monitor_config.dart';
import '../../monitor/presentation/monitor_config_provider.dart';
import '../../monitor/services/background_monitor_service.dart';
import '../data/portfolio_repository.dart';
import '../data/tencent_quote_client.dart';
import '../domain/holding.dart';
import '../domain/quote.dart';
import 'add_holding_dialog.dart';
import 'portfolio_overview_screen.dart';
import 'stock_detail_screen.dart';

// ---------------------------------------------------------------------------
// Shared providers (Task 4/5 can reuse or override these).
// ---------------------------------------------------------------------------

/// Application database. Override in `ProviderScope` to inject a custom
/// [DatabaseFactory] (e.g. `databaseFactoryFfi`) or path.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase();
  ref.onDispose(database.close);
  return database;
});

/// Repository used by the portfolio features.
final portfolioRepositoryProvider = Provider<PortfolioRepository>((ref) {
  return PortfolioRepository(ref.watch(appDatabaseProvider));
});

/// Tencent quote client used by the portfolio features.
final quoteClientProvider = Provider<TencentQuoteClient>((ref) {
  return TencentQuoteClient();
});

/// Holdings list backed by [PortfolioRepository].
class HoldingsNotifier extends AsyncNotifier<List<Holding>> {
  @override
  Future<List<Holding>> build() {
    return ref.watch(portfolioRepositoryProvider).getAllHoldings();
  }

  /// Reloads all holdings from the database.
  Future<void> reload() async {
    final repository = ref.read(portfolioRepositoryProvider);
    state = await AsyncValue.guard(repository.getAllHoldings);
  }

  /// Removes [fullSymbol] optimistically so a dismissed list item leaves the
  /// tree immediately, then persists the deletion.
  Future<void> deleteHolding(String fullSymbol) async {
    final previous = state.value ?? const <Holding>[];
    state = AsyncData<List<Holding>>(
      previous.where((holding) => holding.fullSymbol != fullSymbol).toList(),
    );
    try {
      await ref.read(portfolioRepositoryProvider).deleteHolding(fullSymbol);
    } catch (_) {
      await reload();
      rethrow;
    }
  }

  /// Re-inserts a holding that was just deleted (used by the undo action).
  Future<void> restoreHolding(Holding holding) async {
    await ref.read(portfolioRepositoryProvider).upsertHolding(holding);
    await reload();
  }
}

final holdingsProvider = AsyncNotifierProvider<HoldingsNotifier, List<Holding>>(
  HoldingsNotifier.new,
);

/// Real-time quotes keyed by full symbol.
///
/// Rebuilds automatically whenever [holdingsProvider] changes. The manual
/// "立即刷新" button invalidates this provider, which re-runs
/// [TencentQuoteClient.fetchBatchQuotes]. Task 5 will add periodic refresh on
/// top of this provider.
class QuotesNotifier extends AsyncNotifier<Map<String, StockQuote>> {
  @override
  Future<Map<String, StockQuote>> build() async {
    final holdings = await ref.watch(holdingsProvider.future);
    return _fetch(holdings);
  }

  Future<Map<String, StockQuote>> _fetch(List<Holding> holdings) {
    if (holdings.isEmpty) {
      return Future<Map<String, StockQuote>>.value(
        const <String, StockQuote>{},
      );
    }
    final symbols = holdings.map((holding) => holding.fullSymbol).toList();
    return ref.read(quoteClientProvider).fetchBatchQuotes(symbols);
  }
}

final quotesProvider =
    AsyncNotifierProvider<QuotesNotifier, Map<String, StockQuote>>(
      QuotesNotifier.new,
    );

/// Snapshot of the background watch status shown in the top bar.
class WatchStatus {
  const WatchStatus({
    required this.isRunning,
    required this.isTradingTime,
    this.intervalMinutes = 15,
  });

  final bool isRunning;
  final bool isTradingTime;
  final int intervalMinutes;

  String get statusText => isRunning
      ? '🟢 盯盘运行中（每$intervalMinutes分）'
      : '⚪ 盯盘未运行（每$intervalMinutes分）';

  String get sessionText => isTradingTime ? '交易时段' : '休市';
}

/// Live watch status shown in the top bar of the holdings screen.
///
/// [isRunning] reflects the real foreground-service state (queried via
/// [BackgroundMonitorService.isRunning]) and [intervalMinutes] follows the
/// persisted polling config, so the label always matches reality instead of
/// promising a watch that an OEM ROM killed.
class WatchStatusNotifier extends Notifier<WatchStatus> {
  @override
  WatchStatus build() {
    final config =
        ref.read(monitorConfigProvider).value ?? const MonitorConfig();
    return WatchStatus(
      isRunning: false,
      isTradingTime: TradingHoursChecker.isTradingTime(DateTime.now()),
      intervalMinutes: _clampInterval(config.intervalMinutes),
    );
  }

  /// Re-evaluates the current trading session and polling interval.
  void refreshSession() {
    final config =
        ref.read(monitorConfigProvider).value ?? const MonitorConfig();
    state = WatchStatus(
      isRunning: state.isRunning,
      isTradingTime: TradingHoursChecker.isTradingTime(DateTime.now()),
      intervalMinutes: _clampInterval(config.intervalMinutes),
    );
  }

  /// Sets the real foreground-service running state.
  void setRunning(bool running) {
    state = WatchStatus(
      isRunning: running,
      isTradingTime: state.isTradingTime,
      intervalMinutes: state.intervalMinutes,
    );
  }

  static int _clampInterval(int minutes) => minutes < 1 ? 1 : minutes;
}

final watchStatusProvider = NotifierProvider<WatchStatusNotifier, WatchStatus>(
  WatchStatusNotifier.new,
);

// ---------------------------------------------------------------------------
// Summary math
// ---------------------------------------------------------------------------

/// Aggregated portfolio totals computed from holdings and their quotes.
class PortfolioSummary {
  const PortfolioSummary({
    required this.totalMarketValue,
    required this.todayPnl,
    required this.todayPnlPct,
    required this.totalPnl,
    required this.totalPnlPct,
    required this.quotedCount,
    required this.totalCount,
  });

  factory PortfolioSummary.fromHoldings(
    List<Holding> holdings,
    Map<String, StockQuote> quotes,
  ) {
    var totalMarketValue = 0.0;
    var todayPnl = 0.0;
    var todayBase = 0.0;
    var totalPnl = 0.0;
    var totalCost = 0.0;
    var quotedCount = 0;

    for (final holding in holdings) {
      final quote = quotes[holding.fullSymbol];
      if (quote == null) {
        continue;
      }
      quotedCount++;
      totalMarketValue += holding.marketValue(quote);
      todayPnl += holding.todayPnl(quote);
      todayBase += quote.prevClose * holding.shares;
      totalPnl += holding.totalPnl(quote);
      final cost = holding.costPrice;
      if (cost != null && cost.isFinite && cost > 0) {
        totalCost += cost * holding.shares;
      }
    }

    final todayPct = todayBase > 0
        ? _finiteOrZero(todayPnl / todayBase * 100)
        : 0.0;
    final totalPct = totalCost > 0
        ? _finiteOrZero(totalPnl / totalCost * 100)
        : 0.0;

    return PortfolioSummary(
      totalMarketValue: _finiteOrZero(totalMarketValue),
      todayPnl: _finiteOrZero(todayPnl),
      todayPnlPct: todayPct,
      totalPnl: _finiteOrZero(totalPnl),
      totalPnlPct: totalPct,
      quotedCount: quotedCount,
      totalCount: holdings.length,
    );
  }

  final double totalMarketValue;
  final double todayPnl;
  final double todayPnlPct;
  final double totalPnl;
  final double totalPnlPct;
  final int quotedCount;
  final int totalCount;

  static double _finiteOrZero(double value) => value.isFinite ? value : 0.0;
}

// ---------------------------------------------------------------------------
// Formatting helpers (A-share convention: red = up, green = down).
// ---------------------------------------------------------------------------

const Color _upColor = Color(0xFFD32F2F);
const Color _downColor = Color(0xFF2E7D32);
final NumberFormat _moneyFormat = NumberFormat('#,##0.00');

Color _pnlColor(double value, Color neutral) {
  if (value > 0) {
    return _upColor;
  }
  if (value < 0) {
    return _downColor;
  }
  return neutral;
}

String _signedMoney(double value) {
  final sign = value > 0 ? '+' : '';
  return '$sign${_moneyFormat.format(value)}';
}

String _signedPercent(double value) {
  final sign = value > 0 ? '+' : '';
  return '$sign${value.toStringAsFixed(2)}%';
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// Tab 1: holdings dashboard with summary, quote list and add/edit dialog.
class PortfolioScreen extends ConsumerStatefulWidget {
  const PortfolioScreen({super.key});

  @override
  ConsumerState<PortfolioScreen> createState() => _PortfolioScreenState();
}

class _PortfolioScreenState extends ConsumerState<PortfolioScreen>
    with WidgetsBindingObserver {
  bool _isRefreshing = false;

  /// One-minute ticker that refreshes quotes once the configured polling
  /// interval has elapsed, so the holdings screen tracks the background
  /// monitor without manual pulls. Runs only while the app is visible.
  ///
  /// "Due" is derived from the tick count (one tick per minute) instead of
  /// wall-clock time so the schedule stays deterministic in tests and drift
  /// can never accumulate across a foreground session.
  Timer? _autoRefreshTicker;
  int _tickCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startAutoRefreshTicker();
    unawaited(_syncRunningState());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopAutoRefreshTicker();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Returning to the app: refresh immediately so the screen never shows
      // stale prices, then restart the ticker on a fresh interval.
      _startAutoRefreshTicker();
      unawaited(_refreshQuotes());
      unawaited(_syncRunningState());
    } else if (state == AppLifecycleState.paused) {
      _stopAutoRefreshTicker();
    }
  }

  void _startAutoRefreshTicker() {
    _stopAutoRefreshTicker();
    _tickCount = 0;
    _autoRefreshTicker = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(_onAutoRefreshTick()),
    );
  }

  void _stopAutoRefreshTicker() {
    _autoRefreshTicker?.cancel();
    _autoRefreshTicker = null;
  }

  Future<void> _onAutoRefreshTick() async {
    _tickCount++;
    final config =
        ref.read(monitorConfigProvider).value ?? const MonitorConfig();
    final intervalMinutes =
        config.intervalMinutes < 1 ? 1 : config.intervalMinutes;
    final now = DateTime.now();
    final inSession =
        !config.onlyTradingHours || TradingHoursChecker.isTradingTime(now);
    if (_tickCount % intervalMinutes == 0) {
      if (inSession) {
        await _refreshQuotes();
      } else {
        ref.read(watchStatusProvider.notifier).refreshSession();
      }
    } else {
      ref.read(watchStatusProvider.notifier).refreshSession();
    }
    // Re-check the real service state every five ticks so the status line
    // does not claim "盯盘运行中" after the system killed the service.
    if (_tickCount % 5 == 0) {
      unawaited(_syncRunningState());
    }
  }

  /// Re-checks the real foreground-service state via the platform channel.
  Future<void> _syncRunningState() async {
    var running = false;
    try {
      running = await BackgroundMonitorService.instance?.isRunning() ?? false;
    } catch (error, stackTrace) {
      debugPrint(
        'PortfolioScreen: isRunning check failed: $error\n$stackTrace',
      );
    }
    if (mounted) {
      ref.read(watchStatusProvider.notifier).setRunning(running);
    }
  }

  /// Refetches quotes without the pull-to-refresh spinner; used by the
  /// auto-refresh ticker.
  Future<void> _refreshQuotes() async {
    ref.read(watchStatusProvider.notifier).refreshSession();
    try {
      ref.invalidate(quotesProvider);
      await ref.read(quotesProvider.future);
    } catch (_) {
      // Errors are exposed through quotesProvider's AsyncValue state.
    }
  }

  Future<void> _handleRefresh() async {
    if (_isRefreshing) {
      return;
    }
    setState(() => _isRefreshing = true);
    // A manual pull counts as a refresh for the auto-refresh schedule.
    _tickCount = 0;
    try {
      await _refreshQuotes();
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  Future<void> _openAddDialog() async {
    final saved = await AddHoldingDialog.show(
      context,
      repository: ref.read(portfolioRepositoryProvider),
      quoteClient: ref.read(quoteClientProvider),
    );
    if (!saved || !mounted) {
      return;
    }
    ref.read(watchStatusProvider.notifier).refreshSession();
    await ref.read(holdingsProvider.notifier).reload();
  }

  Future<void> _openEditDialog(Holding holding) async {
    final saved = await AddHoldingDialog.show(
      context,
      repository: ref.read(portfolioRepositoryProvider),
      quoteClient: ref.read(quoteClientProvider),
      existing: holding,
    );
    if (!saved || !mounted) {
      return;
    }
    ref.read(watchStatusProvider.notifier).refreshSession();
    await ref.read(holdingsProvider.notifier).reload();
  }

  /// Opens the per-stock detail screen (K-line + deep AI analysis);
  /// long-press still jumps straight to the edit dialog.
  void _openDetail(Holding holding) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StockDetailScreen(holding: holding),
      ),
    );
  }

  Future<bool> _confirmDelete(Holding holding) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除持仓'),
        content: Text('确认删除 ${holding.name}（${holding.code}）吗？'),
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
    return confirmed ?? false;
  }

  Future<void> _deleteHolding(Holding holding) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(holdingsProvider.notifier)
          .deleteHolding(holding.fullSymbol);
      if (!mounted) {
        return;
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('已删除 ${holding.name}（${holding.code}）'),
            action: SnackBarAction(
              label: '撤销',
              onPressed: () => _restoreHolding(holding),
            ),
          ),
        );
    } catch (_) {
      if (!mounted) {
        return;
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('删除失败，请重试')));
    }
  }

  Future<void> _restoreHolding(Holding holding) async {
    try {
      await ref.read(holdingsProvider.notifier).restoreHolding(holding);
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('撤销失败，请重试')));
    }
  }

  Widget _buildHoldingItem(Holding holding, StockQuote? quote) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final priceText = quote == null
        ? '--'
        : quote.currentPrice.toStringAsFixed(2);
    final changeText = quote == null
        ? '--'
        : _signedPercent(quote.changePercent);
    final changeColor = quote == null
        ? neutral
        : _pnlColor(quote.changePercent, neutral);
    final marketValueText = quote == null
        ? '--'
        : _moneyFormat.format(holding.marketValue(quote));
    final costText = holding.costPrice == null
        ? '--'
        : holding.costPrice!.toStringAsFixed(2);

    return Dismissible(
      key: ValueKey<String>('holding-${holding.fullSymbol}'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmDelete(holding),
      onDismissed: (_) => _deleteHolding(holding),
      background: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        padding: const EdgeInsets.only(right: 24),
        alignment: Alignment.centerRight,
        decoration: BoxDecoration(
          color: theme.colorScheme.error,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.delete_outline, color: theme.colorScheme.onError),
            const SizedBox(width: 4),
            Text(
              '删除',
              style: TextStyle(
                color: theme.colorScheme.onError,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDetail(holding),
          onLongPress: () => _openEditDialog(holding),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${holding.name}(${holding.code})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '持仓 ${holding.shares} 股 · 成本价 $costText',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: neutral,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '市值 $marketValueText',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Text(
                      priceText,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      changeText,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: changeColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHoldingsContent({
    required List<Holding> holdings,
    required Map<String, StockQuote> quotes,
    required PortfolioSummary summary,
    required AsyncValue<Map<String, StockQuote>> quotesAsync,
  }) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 96),
      children: <Widget>[
        _SummaryCard(
          summary: summary,
          quotesAsync: quotesAsync,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const PortfolioOverviewScreen(),
              ),
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: <Widget>[
              Text(
                '持仓列表',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '共 ${holdings.length} 只',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        ...holdings.map(
          (holding) => _buildHoldingItem(holding, quotes[holding.fullSymbol]),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final holdingsAsync = ref.watch(holdingsProvider);
    final quotesAsync = ref.watch(quotesProvider);
    final watchStatus = ref.watch(watchStatusProvider);

    final holdings = holdingsAsync.value ?? const <Holding>[];
    final quotes = quotesAsync.value ?? const <String, StockQuote>{};
    final summary = PortfolioSummary.fromHoldings(holdings, quotes);

    return Scaffold(
      appBar: AppBar(title: const Text('持仓盯盘')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openAddDialog,
        icon: const Icon(Icons.add),
        label: const Text('添加股票'),
      ),
      body: Column(
        children: <Widget>[
          _StatusBar(
            status: watchStatus,
            isRefreshing: _isRefreshing,
            quotes: quotes,
            onRefresh: _handleRefresh,
          ),
          Expanded(
            child: holdingsAsync.when(
              data: (list) => list.isEmpty
                  ? const _EmptyHoldingsView()
                  : _buildHoldingsContent(
                      holdings: list,
                      quotes: quotes,
                      summary: summary,
                      quotesAsync: quotesAsync,
                    ),
              error: (error, stackTrace) => _HoldingsErrorView(
                error: error,
                onRetry: () => ref.invalidate(holdingsProvider),
              ),
              loading: () => holdings.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : _buildHoldingsContent(
                      holdings: holdings,
                      quotes: quotes,
                      summary: summary,
                      quotesAsync: quotesAsync,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sub-widgets
// ---------------------------------------------------------------------------

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.status,
    required this.isRefreshing,
    required this.quotes,
    required this.onRefresh,
  });

  static final DateFormat _timeFormat = DateFormat('HH:mm:ss');

  final WatchStatus status;
  final bool isRefreshing;
  final Map<String, StockQuote> quotes;
  final Future<void> Function() onRefresh;

  String? _latestQuoteTimeText() {
    DateTime? latest;
    for (final quote in quotes.values) {
      if (latest == null || quote.updatedAt.isAfter(latest)) {
        latest = quote.updatedAt;
      }
    }
    if (latest == null) {
      return null;
    }
    return '行情 ${_timeFormat.format(latest)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quoteTimeText = _latestQuoteTimeText();
    final subParts = <String>[status.sessionText, ?quoteTimeText];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  status.statusText,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subParts.join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            onPressed: isRefreshing ? null : () => onRefresh(),
            icon: isRefreshing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            label: const Text('立即刷新'),
          ),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.summary,
    required this.quotesAsync,
    required this.onTap,
  });

  final PortfolioSummary summary;
  final AsyncValue<Map<String, StockQuote>> quotesAsync;
  final VoidCallback onTap;

  String? get _note {
    final quotes = quotesAsync.value;
    if (quotesAsync.isLoading && (quotes == null || quotes.isEmpty)) {
      return '行情加载中…';
    }
    if (quotesAsync.hasError) {
      return '行情获取失败';
    }
    final missing = summary.totalCount - summary.quotedCount;
    if (summary.totalCount > 0 && missing > 0) {
      return '$missing 只暂无行情';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final note = _note;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    '持仓汇总',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: neutral,
                  ),
                  const Spacer(),
                  if (note != null)
                    Text(
                      note,
                      style: theme.textTheme.bodySmall?.copyWith(color: neutral),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            Text(
              '总持仓市值（元）',
              style: theme.textTheme.bodySmall?.copyWith(color: neutral),
            ),
            const SizedBox(height: 4),
            Text(
              _moneyFormat.format(summary.totalMarketValue),
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const Divider(height: 28),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: _PnlBlock(
                    label: '今日盈亏',
                    amount: summary.todayPnl,
                    pct: summary.todayPnlPct,
                  ),
                ),
                Container(
                  width: 1,
                  height: 56,
                  color: theme.colorScheme.outlineVariant,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: _PnlBlock(
                      label: '累计盈亏',
                      amount: summary.totalPnl,
                      pct: summary.totalPnlPct,
                    ),
                  ),
                ),
              ],
            ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PnlBlock extends StatelessWidget {
  const _PnlBlock({
    required this.label,
    required this.amount,
    required this.pct,
  });

  final String label;
  final double amount;
  final double pct;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: theme.textTheme.bodySmall?.copyWith(color: neutral)),
        const SizedBox(height: 4),
        Text(
          _signedMoney(amount),
          style: theme.textTheme.titleMedium?.copyWith(
            color: _pnlColor(amount, neutral),
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          _signedPercent(pct),
          style: theme.textTheme.bodySmall?.copyWith(
            color: _pnlColor(pct, neutral),
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _EmptyHoldingsView extends StatelessWidget {
  const _EmptyHoldingsView();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.inbox_outlined,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text('暂无持仓', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '点击右下角“添加股票”，输入代码并确认后开始盯盘。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoldingsErrorView extends StatelessWidget {
  const _HoldingsErrorView({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 12),
            Text('加载持仓失败', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '$error',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
