import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart';
import '../../../core/widgets/multi_line_chart.dart';
import '../../portfolio/data/tencent_quote_client.dart';
import '../../portfolio/domain/quote.dart';
import '../../portfolio/presentation/portfolio_screen.dart' show quoteClientProvider;
import '../data/sim_repository.dart';
import '../domain/sim_engine.dart';
import 'ai_sim_screen.dart';

/// Repository for the paper-trading account, wired like the other feature
/// repositories.
final simRepositoryProvider = Provider<SimRepository>((ref) {
  return SimRepository(AppDatabase());
});

/// Paper-trading tab: ¥1,000,000 of virtual cash, real quotes, A-share rules
/// (100-share lots, T+1), fees, an equity curve and a race against 沪深300.
class SimTradingScreen extends ConsumerStatefulWidget {
  const SimTradingScreen({super.key});

  @override
  ConsumerState<SimTradingScreen> createState() => _SimTradingScreenState();
}

class _SimTradingScreenState extends ConsumerState<SimTradingScreen> {
  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);
  static const String _benchmarkSymbol = 'sh000300';

  bool _loading = true;
  String? _error;
  SimAccount? _account;
  List<SimPosition> _positions = const <SimPosition>[];
  List<SimTrade> _trades = const <SimTrade>[];
  Map<String, StockQuote> _quotes = const <String, StockQuote>{};
  List<SimSnapshot> _snapshots = const <SimSnapshot>[];
  List<LinePoint> _benchmark = const <LinePoint>[];
  double _benchmarkReturnPct = 0;
  bool _hasBenchmark = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final repository = ref.read(simRepositoryProvider);
    final quoteClient = ref.read(quoteClientProvider);
    try {
      final account = await repository.getOrCreateAccount();
      var positions = await repository.getPositions();
      final today = SimEngine.formatDate(DateTime.now());
      positions = SimEngine.refreshSellable(positions, today);
      for (final position in positions) {
        if (position.lastBuyDate.compareTo(today) < 0) {
          await repository.upsertPosition(position);
        }
      }
      final trades = await repository.getTrades(limit: 50);

      Map<String, StockQuote> quotes = const <String, StockQuote>{};
      if (positions.isNotEmpty) {
        quotes = await quoteClient.fetchBatchQuotes(<String>[
          for (final position in positions) position.fullSymbol,
        ]);
      }

      // Daily equity snapshot (upserted so the curve grows over time).
      var positionValue = 0.0;
      for (final position in positions) {
        final quote = quotes[position.fullSymbol];
        final price = quote?.currentPrice ?? position.avgCost;
        if (price > 0) {
          positionValue += price * position.quantity;
        }
      }
      final totalAsset = account.cash + positionValue;
      try {
        await repository.upsertSnapshot(
          SimSnapshot(
            date: today,
            totalAsset: totalAsset,
            cash: account.cash,
            positionValue: positionValue,
          ),
        );
      } catch (error, stackTrace) {
        debugPrint('SimTradingScreen: snapshot failed: $error\n$stackTrace');
      }

      final snapshots = await repository.getSnapshots();

      // 沪深300 benchmark since the account was created.
      var benchmark = const <LinePoint>[];
      var benchmarkReturnPct = 0.0;
      var hasBenchmark = false;
      final benchmarkBars = await quoteClient.fetchDailyKline(
        _benchmarkSymbol,
        count: 250,
      );
      if (benchmarkBars.length >= 2) {
        final created = DateTime(
          account.createdAt.year,
          account.createdAt.month,
          account.createdAt.day,
        );
        var base = 0.0;
        for (final bar in benchmarkBars) {
          if (!bar.date.isBefore(created)) {
            base = bar.close;
            break;
          }
          base = bar.close;
        }
        if (base > 0) {
          benchmark = <LinePoint>[
            for (final bar in benchmarkBars)
              if (!bar.date.isBefore(created))
                LinePoint(
                  date: bar.date,
                  value: bar.close / base * account.initialCash,
                ),
          ];
          if (benchmark.length >= 2 && benchmark.first.value > 0) {
            benchmarkReturnPct =
                (benchmark.last.value / benchmark.first.value - 1) * 100;
          }
          hasBenchmark = true;
        }
      }

      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _account = account;
        _positions = positions;
        _trades = trades;
        _quotes = quotes;
        _snapshots = snapshots;
        _benchmark = benchmark;
        _benchmarkReturnPct = benchmarkReturnPct;
        _hasBenchmark = hasBenchmark;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '加载失败:$error';
      });
    }
  }

  Future<void> _resetAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重置模拟盘'),
        content: const Text('将清空全部虚拟持仓与交易记录,并重新获得 100 万虚拟资金。确定吗?'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('重置'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await ref.read(simRepositoryProvider).resetAccount();
    await _load();
  }

  Future<void> _openBuyDialog() async {
    final account = _account;
    if (account == null) {
      return;
    }
    final order = await _BuyDialog.show(
      context,
      cash: account.cash,
      quoteClient: ref.read(quoteClientProvider),
    );
    if (order == null || !mounted) {
      return;
    }
    final repository = ref.read(simRepositoryProvider);
    final today = SimEngine.formatDate(DateTime.now());
    final existing = _positions
        .where((position) => position.fullSymbol == order.quote.fullSymbol)
        .firstOrNull;
    final base = existing ??
        SimPosition(
          fullSymbol: order.quote.fullSymbol,
          name: order.quote.name,
          quantity: 0,
          sellableQty: 0,
          avgCost: 0,
          lastBuyDate: today,
        );
    final result = SimEngine.tryBuy(
      cash: account.cash,
      price: order.quote.currentPrice,
      quantity: order.quantity,
    );
    if (!result.isValid) {
      _showMessage(result.failure ?? '买入失败');
      return;
    }
    final newPosition = base.afterBuy(
      addedQty: result.quantity,
      amount: result.amount,
      fee: result.fee,
      today: today,
    );
    await repository.executeBuy(
      newCash: result.cashAfter,
      position: newPosition,
      trade: SimTrade(
        fullSymbol: order.quote.fullSymbol,
        name: order.quote.name,
        isBuy: true,
        price: order.quote.currentPrice,
        quantity: result.quantity,
        amount: result.amount,
        fee: result.fee,
        tradedAt: DateTime.now(),
      ),
    );
    if (mounted) {
      _showMessage(
        '已买入 ${order.quote.name} ${result.quantity} 股'
        '(成交 ${_formatMoney(result.amount)} 元,手续费 '
        '${result.fee.toStringAsFixed(2)} 元,当日买入 T+1 可卖)',
      );
    }
    await _load();
  }

  Future<void> _openSellDialog(SimPosition position) async {
    final quote = _quotes[position.fullSymbol];
    if (quote == null || quote.currentPrice <= 0) {
      _showMessage('暂无该股行情,无法卖出');
      return;
    }
    final quantity = await _SellDialog.show(
      context,
      position: position,
      price: quote.currentPrice,
    );
    if (quantity == null || quantity <= 0 || !mounted) {
      return;
    }
    final result = SimEngine.trySell(
      price: quote.currentPrice,
      quantity: quantity,
      sellableQty: position.sellableQty,
    );
    if (!result.isValid) {
      _showMessage(result.failure ?? '卖出失败');
      return;
    }
    final account = _account;
    if (account == null) {
      return;
    }
    final repository = ref.read(simRepositoryProvider);
    final newPosition = position.afterSell(result.quantity);
    await repository.executeSell(
      newCash: account.cash + result.amount - result.fee,
      position: newPosition,
      trade: SimTrade(
        fullSymbol: position.fullSymbol,
        name: position.name,
        isBuy: false,
        price: quote.currentPrice,
        quantity: result.quantity,
        amount: result.amount,
        fee: result.fee,
        tradedAt: DateTime.now(),
      ),
    );
    if (mounted) {
      _showMessage(
        '已卖出 ${position.name} ${result.quantity} 股'
        '(回笼 ${_formatMoney(result.amount - result.fee)} 元)',
      );
    }
    await _load();
  }

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  void _openAiSim() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AiSimScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('模拟盘 · 实盘对战'),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('open-ai-sim-button'),
            tooltip: 'AI 自主模拟盘',
            onPressed: _openAiSim,
            icon: const Icon(Icons.smart_toy_outlined),
          ),
          IconButton(
            tooltip: '重置模拟盘',
            onPressed: _loading ? null : _resetAccount,
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 32),
                children: <Widget>[
                  if (_error != null)
                    Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  _buildAiSimEntryCard(theme),
                  _buildAccountCard(theme),
                  _buildEquityCard(theme),
                  _buildPositionsCard(theme),
                  _buildTradeActionsCard(theme),
                  _buildTradesCard(theme),
                ],
              ),
            ),
    );
  }

  Widget _buildAiSimEntryCard(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.only(top: 4),
      child: ListTile(
        key: const ValueKey<String>('ai-sim-entry-tile'),
        leading: Icon(
          Icons.smart_toy_outlined,
          color: theme.colorScheme.primary,
        ),
        title: const Text('AI 自主模拟盘 · 10 万本金'),
        subtitle: const Text('AI 每个轮询周期自动决定买入 / 卖出，查看持仓与盈亏曲线'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _openAiSim,
      ),
    );
  }

  Widget _buildAccountCard(ThemeData theme) {
    final account = _account;
    if (account == null) {
      return const SizedBox.shrink();
    }
    var positionValue = 0.0;
    for (final position in _positions) {
      final quote = _quotes[position.fullSymbol];
      final price = quote?.currentPrice ?? position.avgCost;
      if (price > 0) {
        positionValue += price * position.quantity;
      }
    }
    final totalAsset = account.cash + positionValue;
    final totalReturnPct = (totalAsset / account.initialCash - 1) * 100;
    final returnColor = totalReturnPct >= 0 ? _upColor : _downColor;
    final gap = totalReturnPct - _benchmarkReturnPct;

    return Card(
      margin: const EdgeInsets.only(top: 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  '虚拟账户',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '段位:${SimEngine.rankLabel(totalReturnPct)}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _formatMoney(totalAsset),
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: returnColor,
              ),
            ),
            Text(
              '总收益率 ${_signed(totalReturnPct)}%'
              ' · 初始资金 ${_formatMoney(account.initialCash)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: returnColor,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                _statChip(
                  theme,
                  '可用资金',
                  _formatMoney(account.cash),
                  theme.colorScheme.onSurface,
                ),
                _statChip(
                  theme,
                  '持仓市值',
                  _formatMoney(positionValue),
                  theme.colorScheme.onSurface,
                ),
                _statChip(
                  theme,
                  '持仓数量',
                  '${_positions.length} 只',
                  theme.colorScheme.onSurface,
                ),
                if (_hasBenchmark)
                  _statChip(
                    theme,
                    'PK 沪深300',
                    '${_signed(_benchmarkReturnPct)}% '
                        '(${gap >= 0 ? '领先' : '落后'} '
                        '${_signed(gap)}%)',
                    gap >= 0 ? _upColor : _downColor,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEquityCard(ThemeData theme) {
    final series = <LineSeries>[
      LineSeries(
        label: '模拟账户总资产',
        color: theme.colorScheme.primary,
        points: <LinePoint>[
          for (final snapshot in _snapshots)
            LinePoint(
              date: _parseDate(snapshot.date),
              value: snapshot.totalAsset,
            ),
        ],
      ),
      if (_benchmark.length >= 2)
        LineSeries(
          label: '沪深300(同期)',
          color: const Color(0xFF78909C),
          points: _benchmark,
        ),
    ];
    final chartSeries = <LineSeries>[
      for (final entry in series)
        if (entry.points.length >= 2) entry,
    ];
    if (chartSeries.isEmpty) {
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
              '资产走势 · PK 沪深300',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            MultiLineChart(series: chartSeries),
          ],
        ),
      ),
    );
  }

  Widget _buildPositionsCard(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '虚拟持仓(${_positions.length})',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            if (_positions.isEmpty)
              Text(
                '暂无持仓。点击下方「买入」按钮,输入股票代码开始第一笔虚拟交易。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final position in _positions)
                _positionTile(theme, position),
          ],
        ),
      ),
    );
  }

  Widget _positionTile(ThemeData theme, SimPosition position) {
    final quote = _quotes[position.fullSymbol];
    final price = quote?.currentPrice ?? position.avgCost;
    final changePct = quote?.changePercent ?? 0;
    final marketValue = price * position.quantity;
    final pnl = (price - position.avgCost) * position.quantity;
    final changeColor = changePct > 0
        ? _upColor
        : changePct < 0
        ? _downColor
        : theme.colorScheme.onSurfaceVariant;

    return InkWell(
      onTap: () => _openSellDialog(position),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    position.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${position.quantity} 股 · 可卖 ${position.sellableQty}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Text(
                    price.toStringAsFixed(2),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: changeColor,
                    ),
                  ),
                  Text(
                    '${_signed(changePct)}%',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: changeColor,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Text(
                    _formatMoney(marketValue),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '盈亏 ${_signed(pnl)} 元',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: pnl >= 0 ? _upColor : _downColor,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.sell_outlined,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTradeActionsCard(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '虚拟交易',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '真实行情成交;A 股规则:买入 100 股整数倍、T+1 卖出、'
              '佣金万2.5(最低5元)+卖出印花税万5。点持仓可卖出。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _openBuyDialog,
                icon: const Icon(Icons.add_shopping_cart),
                label: const Text('买入'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTradesCard(ThemeData theme) {
    if (_trades.isEmpty) {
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
              '交易记录(${_trades.length})',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            for (final trade in _trades)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 96,
                      child: Text(
                        _timeLabel(trade.tradedAt),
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
                        trade.isBuy ? '买' : '卖',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: trade.isBuy ? _upColor : _downColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${trade.name} ${trade.price.toStringAsFixed(2)} 元 × '
                        '${trade.quantity} 股',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    Text(
                      '${_formatMoney(trade.amount)} 元',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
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

  Widget _statChip(ThemeData theme, String label, String value, Color color) {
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

  static String _signed(double value) =>
      '${value >= 0 ? '+' : ''}${value.toStringAsFixed(2)}';

  static String _formatMoney(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}万';
    }
    return value.toStringAsFixed(2);
  }

  static DateTime _parseDate(String date) {
    final parts = date.split('-');
    if (parts.length == 3) {
      final year = int.tryParse(parts[0]);
      final month = int.tryParse(parts[1]);
      final day = int.tryParse(parts[2]);
      if (year != null && month != null && day != null) {
        return DateTime(year, month, day);
      }
    }
    return DateTime.now();
  }

  static String _timeLabel(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$month-$day $hour:$minute';
  }
}

/// A validated buy request produced by [_BuyDialog].
class _BuyOrder {
  const _BuyOrder({required this.quote, required this.quantity});

  final StockQuote quote;
  final int quantity;
}

/// Buy dialog: code lookup, live price, quantity stepper and quick-fill chips.
class _BuyDialog extends StatefulWidget {
  const _BuyDialog({required this.cash, required this.quoteClient});

  final double cash;
  final TencentQuoteClient quoteClient;

  static Future<_BuyOrder?> show(
    BuildContext context, {
    required double cash,
    required TencentQuoteClient quoteClient,
  }) {
    return showDialog<_BuyOrder>(
      context: context,
      builder: (_) => _BuyDialog(cash: cash, quoteClient: quoteClient),
    );
  }

  @override
  State<_BuyDialog> createState() => _BuyDialogState();
}

class _BuyDialogState extends State<_BuyDialog> {
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _qtyController = TextEditingController();

  StockQuote? _quote;
  bool _searching = false;
  String? _error;

  @override
  void dispose() {
    _codeController.dispose();
    _qtyController.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() => _error = '请输入 6 位股票代码');
      return;
    }
    setState(() {
      _searching = true;
      _error = null;
      _quote = null;
    });
    final quote = await widget.quoteClient.fetchQuote(code);
    if (!mounted) {
      return;
    }
    setState(() {
      _searching = false;
      if (quote == null || quote.currentPrice <= 0) {
        _error = '未查询到该代码的行情,请检查代码是否正确';
      } else {
        _quote = quote;
      }
    });
  }

  void _fillRatio(double ratio) {
    final quote = _quote;
    if (quote == null || quote.currentPrice <= 0) {
      return;
    }
    final qty = (widget.cash * ratio / quote.currentPrice).floor();
    setState(() {
      _qtyController.text = '${qty ~/ 100 * 100}';
    });
  }

  void _confirm() {
    final quote = _quote;
    if (quote == null || quote.currentPrice <= 0) {
      setState(() => _error = '请先查询股票行情');
      return;
    }
    final qty = int.tryParse(_qtyController.text.trim());
    if (qty == null || qty < 100 || qty % 100 != 0) {
      setState(() => _error = '买入数量必须是 100 股的整数倍');
      return;
    }
    final result = SimEngine.tryBuy(
      cash: widget.cash,
      price: quote.currentPrice,
      quantity: qty,
    );
    if (!result.isValid) {
      setState(() => _error = result.failure);
      return;
    }
    Navigator.of(context).pop(_BuyOrder(quote: quote, quantity: qty));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quote = _quote;
    return AlertDialog(
      title: const Text('买入(虚拟交易)'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _codeController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '股票代码',
                      hintText: '如 600519',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _searching ? null : _search,
                  child: Text(_searching ? '查询中…' : '查询'),
                ),
              ],
            ),
            if (quote != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                '${quote.name} · 现价 ${quote.currentPrice.toStringAsFixed(2)} 元'
                '(${_signedPct(quote.changePercent)})',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _qtyController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '买入数量(股)',
                  hintText: '100 的整数倍',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: <Widget>[
                  ActionChip(
                    label: const Text('¼仓'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _fillRatio(0.25),
                  ),
                  ActionChip(
                    label: const Text('½仓'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _fillRatio(0.5),
                  ),
                  ActionChip(
                    label: const Text('全仓'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _fillRatio(0.99),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '可用资金 ${_formatMoney(widget.cash)} 元;'
                '预计手续费 ${_estimateFee(quote)} 元',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: quote == null ? null : _confirm,
          child: const Text('确认买入'),
        ),
      ],
    );
  }

  String _estimateFee(StockQuote quote) {
    final qty = int.tryParse(_qtyController.text.trim());
    if (qty == null || qty <= 0) {
      return '--';
    }
    return SimEngine.buyFee(qty * quote.currentPrice).toStringAsFixed(2);
  }

  static String _signedPct(double value) =>
      '${value >= 0 ? '+' : ''}${value.toStringAsFixed(2)}%';

  static String _formatMoney(double value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(2)}万';
    }
    return value.toStringAsFixed(2);
  }
}

/// Sell dialog: quantity input (default all sellable), quick chips.
class _SellDialog extends StatefulWidget {
  const _SellDialog({required this.position, required this.price});

  final SimPosition position;
  final double price;

  static Future<int?> show(
    BuildContext context, {
    required SimPosition position,
    required double price,
  }) {
    return showDialog<int>(
      context: context,
      builder: (_) => _SellDialog(position: position, price: price),
    );
  }

  @override
  State<_SellDialog> createState() => _SellDialogState();
}

class _SellDialogState extends State<_SellDialog> {
  late final TextEditingController _qtyController = TextEditingController(
    text: '${widget.position.sellableQty}',
  );
  String? _error;

  @override
  void dispose() {
    _qtyController.dispose();
    super.dispose();
  }

  void _confirm() {
    final qty = int.tryParse(_qtyController.text.trim());
    if (qty == null || qty <= 0) {
      setState(() => _error = '请输入卖出数量');
      return;
    }
    final result = SimEngine.trySell(
      price: widget.price,
      quantity: qty,
      sellableQty: widget.position.sellableQty,
    );
    if (!result.isValid) {
      setState(() => _error = result.failure);
      return;
    }
    Navigator.of(context).pop(qty);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final position = widget.position;
    return AlertDialog(
      title: Text('卖出 ${position.name}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '现价 ${widget.price.toStringAsFixed(2)} 元'
              ' · 持有 ${position.quantity} 股 · 可卖 ${position.sellableQty} 股',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _qtyController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '卖出数量(股)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: <Widget>[
                ActionChip(
                  label: const Text('全部卖出'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    _qtyController.text = '${position.sellableQty}';
                  }),
                ),
                if (position.sellableQty >= 200)
                  ActionChip(
                    label: const Text('卖一半'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _qtyController.text =
                          '${position.sellableQty ~/ 2 ~/ 100 * 100}';
                    }),
                  ),
              ],
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _confirm, child: const Text('确认卖出')),
      ],
    );
  }
}
