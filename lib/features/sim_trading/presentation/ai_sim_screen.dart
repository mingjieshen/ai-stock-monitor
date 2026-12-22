import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/utils/trading_hours_checker.dart';
import '../../../core/widgets/multi_line_chart.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show llmSettingsRepositoryProvider;
import '../../portfolio/domain/quote.dart';
import '../../portfolio/presentation/portfolio_screen.dart'
    show appDatabaseProvider, quoteClientProvider;
import '../data/ai_sim_repository.dart';
import '../data/ai_sim_settings_repository.dart';
import '../domain/ai_sim_engine.dart';
import '../domain/sim_engine.dart';
import '../services/ai_sim_trader.dart';

/// Repository for the AI-managed paper-trading account.
final aiSimRepositoryProvider = Provider<AiSimRepository>((ref) {
  return AiSimRepository(ref.watch(appDatabaseProvider));
});

/// On/off switch for the AI-managed paper-trading account.
final aiSimSettingsRepositoryProvider = Provider<AiSimSettingsRepository>((
  ref,
) {
  return AiSimSettingsRepository();
});

/// Trader used by the "立即让 AI 决策" button.
final aiSimTraderProvider = Provider<AiSimTrader>((ref) {
  return AiSimTrader(
    repository: ref.watch(aiSimRepositoryProvider),
    quoteClient: ref.watch(quoteClientProvider),
    llmSettings: ref.watch(llmSettingsRepositoryProvider),
    settingsRepository: ref.watch(aiSimSettingsRepositoryProvider),
  );
});

/// AI-managed paper-trading account: ¥100,000 virtual cash, the configured
/// LLM decides buys/sells once per polling cycle, A-share rules and risk caps
/// are enforced locally, and every decision appends a point to the P&L curve.
class AiSimScreen extends ConsumerStatefulWidget {
  const AiSimScreen({super.key});

  @override
  ConsumerState<AiSimScreen> createState() => _AiSimScreenState();
}

class _AiSimScreenState extends ConsumerState<AiSimScreen> {
  static const Color _upColor = Color(0xFFE53935);
  static const Color _downColor = Color(0xFF43A047);

  bool _loading = true;
  bool _running = false;
  String? _error;
  AiSimAccount? _account;
  List<SimPosition> _positions = const <SimPosition>[];
  List<AiSimTrade> _trades = const <AiSimTrade>[];
  List<AiSimEquityPoint> _points = const <AiSimEquityPoint>[];
  Map<String, StockQuote> _quotes = const <String, StockQuote>{};
  bool _enabled = false;
  bool _hasLlmKey = false;
  String _modelName = '';
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final repository = ref.read(aiSimRepositoryProvider);
    final quoteClient = ref.read(quoteClientProvider);
    try {
      final now = DateTime.now();
      final account = await repository.getOrCreateAccount(now: now);
      final today = SimEngine.formatDate(now);
      final stored = await repository.getPositions();
      final positions = SimEngine.refreshSellable(stored, today);
      for (var i = 0; i < positions.length; i++) {
        if (positions[i].sellableQty != stored[i].sellableQty) {
          await repository.upsertPosition(positions[i]);
        }
      }
      final trades = await repository.getTrades(limit: 50);
      final points = await repository.getEquityPoints(limit: 600);

      var quotes = const <String, StockQuote>{};
      if (positions.isNotEmpty) {
        quotes = await quoteClient.fetchBatchQuotes(<String>[
          for (final position in positions) position.fullSymbol,
        ]);
      }

      final enabled = await ref
          .read(aiSimSettingsRepositoryProvider)
          .isEnabled();
      final llmSettings = ref.read(llmSettingsRepositoryProvider);
      final provider = await llmSettings.getActiveProviderConfig();
      final apiKey = await llmSettings.getApiKey(provider.id);
      final hasKey =
          apiKey != null &&
          apiKey.trim().isNotEmpty &&
          provider.baseUrl.trim().isNotEmpty;

      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = null;
        _account = account;
        _positions = positions;
        _trades = trades;
        _points = points;
        _quotes = quotes;
        _enabled = enabled;
        _hasLlmKey = hasKey;
        _modelName = provider.modelName;
        _now = now;
      });
    } catch (error, stackTrace) {
      if (!mounted) {
        return;
      }
      debugPrint('AiSimScreen: load failed: $error\n$stackTrace');
      setState(() {
        _loading = false;
        _error = '加载失败：$error';
      });
    }
  }

  Future<void> _runNow() async {
    if (_running) {
      return;
    }
    setState(() => _running = true);
    String message;
    try {
      final result = await ref.read(aiSimTraderProvider).runCycle();
      message = result.message.isEmpty ? '本轮无结果' : result.message;
    } catch (error) {
      message = '决策失败：$error';
    }
    if (mounted) {
      setState(() => _running = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
    await _load(silent: true);
  }

  Future<void> _resetAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重置 AI 模拟盘'),
        content: const Text(
          '将清空 AI 自主模拟盘的全部虚拟持仓、交易记录与盈亏曲线，并重新获得 10 万虚拟本金。确定吗？',
        ),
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
    await ref.read(aiSimRepositoryProvider).resetAccount();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 自主模拟盘'),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('ai-sim-reset-button'),
            tooltip: '重置 AI 模拟盘',
            onPressed: _loading || _running ? null : _resetAccount,
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => _load(silent: true),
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
                  _buildStatusCard(theme),
                  _buildAccountCard(theme),
                  _buildEquityCard(theme),
                  _buildPositionsCard(theme),
                  _buildTradesCard(theme),
                  _buildActionCard(theme),
                ],
              ),
            ),
    );
  }

  Widget _buildStatusCard(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final isTrading = TradingHoursChecker.isTradingTime(_now);
    final IconData icon;
    final Color color;
    final String text;
    if (!_enabled) {
      icon = Icons.power_settings_new;
      color = neutral;
      text = '未开启：请到「设置 → AI 自主模拟盘」打开开关。';
    } else if (!_hasLlmKey) {
      icon = Icons.key_off_outlined;
      color = const Color(0xFFF57C00);
      text = '已开启，但还没有配置大模型 API Key：请到「设置 → 大模型配置」填写。';
    } else if (!isTrading) {
      icon = Icons.nightlight_outlined;
      color = neutral;
      text = '已开启 · 当前休市：交易日 09:15-11:30 / 13:00-15:00 才会自动决策。';
    } else {
      icon = Icons.smart_toy_outlined;
      color = theme.colorScheme.primary;
      text = '已开启 · 交易时段中：每个轮询周期由 AI 自动判断买入 / 卖出。';
    }
    final lastError = _account?.lastError;
    return Card(
      key: const ValueKey<String>('ai-sim-status-card'),
      margin: const EdgeInsets.only(top: 4),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    text,
                    style: theme.textTheme.bodySmall?.copyWith(color: color),
                  ),
                ),
              ],
            ),
            if (lastError != null && lastError.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                '上次失败：$lastError',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAccountCard(ThemeData theme) {
    final account = _account;
    if (account == null) {
      return const SizedBox.shrink();
    }
    final totalAsset = AiSimEngine.computeTotalAsset(
      cash: account.cash,
      positions: _positions,
      quotes: _quotes,
    );
    final positionValue = totalAsset - account.cash;
    final totalPnl = totalAsset - account.initialCash;
    final totalReturnPct = account.initialCash > 0
        ? totalPnl / account.initialCash * 100
        : 0.0;
    final returnColor = totalPnl >= 0 ? _upColor : _downColor;
    final lastDecisionAt = account.lastDecisionAt;
    final summary = account.lastSummary?.trim() ?? '';
    final model = account.lastModel?.trim() ?? '';

    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  'AI 虚拟账户',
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
                    '段位：${SimEngine.rankLabel(totalReturnPct)}',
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
              '¥${_formatYuan(totalAsset)}',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: returnColor,
              ),
            ),
            Text(
              '总收益率 ${_signed(totalReturnPct)}%'
              ' · 累计盈亏 ${_signedYuan(totalPnl)} 元'
              ' · 初始资金 ¥${_formatYuan(account.initialCash)}',
              style: theme.textTheme.bodySmall?.copyWith(color: returnColor),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                _statChip(
                  theme,
                  '可用资金',
                  '¥${_formatYuan(account.cash)}',
                  theme.colorScheme.onSurface,
                ),
                _statChip(
                  theme,
                  '持仓市值',
                  '¥${_formatYuan(positionValue)}',
                  theme.colorScheme.onSurface,
                ),
                _statChip(
                  theme,
                  '持仓数量',
                  '${_positions.length}/${AiSimEngine.maxPositions} 只',
                  theme.colorScheme.onSurface,
                ),
              ],
            ),
            const Divider(height: 22),
            if (lastDecisionAt != null) ...<Widget>[
              Text(
                '上次决策 ${_formatDateTime(lastDecisionAt)}'
                '${model.isEmpty ? '' : ' · $model'}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (summary.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text('AI 观点：$summary', style: theme.textTheme.bodyMedium),
              ],
            ] else
              Text(
                'AI 还没有做过决策。开启功能后，每个交易时段的轮询周期会自动决策一次；'
                '也可以点下方「立即让 AI 决策」。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEquityCard(ThemeData theme) {
    final points = <LinePoint>[
      for (final point in _points)
        LinePoint(date: point.recordedAt, value: point.totalAsset),
    ];
    final hasChart = points.length >= 2;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '盈亏曲线',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '净值走势（起点 = 100，每轮 AI 决策后记录一个点；点击曲线可查看数值）',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (hasChart)
              MultiLineChart(
                series: <LineSeries>[
                  LineSeries(
                    label: 'AI 账户净值',
                    color: theme.colorScheme.primary,
                    points: points,
                  ),
                ],
                showTime: true,
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    '暂无足够数据：至少完成一次轮询决策后才会绘制曲线',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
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
              'AI 持仓（${_positions.length}）',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            if (_positions.isEmpty)
              Text(
                '当前空仓。AI 会在下一次轮询时决定是否建仓。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final position in _positions) _positionTile(theme, position),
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

    return Padding(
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
                  '${position.quantity} 股 · 可卖 ${position.sellableQty} · '
                  '成本 ${position.avgCost.toStringAsFixed(2)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
                  '¥${_formatYuan(marketValue)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '盈亏 ${_signedYuan(pnl)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: pnl >= 0 ? _upColor : _downColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTradesCard(ThemeData theme) {
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'AI 交易记录（${_trades.length}）',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            if (_trades.isEmpty)
              Text(
                '还没有交易记录。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final trade in _trades) _tradeTile(theme, trade),
          ],
        ),
      ),
    );
  }

  Widget _tradeTile(ThemeData theme, AiSimTrade trade) {
    final reason = trade.reason.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              SizedBox(
                width: 84,
                child: Text(
                  _timeLabel(trade.tradedAt),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: (trade.isBuy ? _upColor : _downColor).withValues(
                    alpha: 0.12,
                  ),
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
                '${_formatYuan(trade.amount)} 元',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if (reason.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 84, top: 2),
              child: Text(
                '理由：$reason',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildActionCard(ThemeData theme) {
    final isTrading = TradingHoursChecker.isTradingTime(_now);
    final canRun = _enabled && _hasLlmKey && isTrading && !_running;
    String? hint;
    if (!_enabled) {
      hint = '功能未开启：请到「设置 → AI 自主模拟盘」打开开关';
    } else if (!_hasLlmKey) {
      hint = '需要先在「设置 → 大模型配置」填写 API Key';
    } else if (!isTrading) {
      hint = '当前非交易时段：交易日 09:15-11:30 / 13:00-15:00 才能决策';
    }
    final modelLabel = _modelName.trim().isEmpty ? '未配置' : _modelName.trim();
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'AI 自主决策',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '规则：本金 10 万；每次轮询（间隔取自「监控设置」）判断一次是否买卖，'
              '只在 A 股交易时段决策；最多持有 ${AiSimEngine.maxPositions} 只、'
              '单只不超过总资产的 '
              '${(AiSimEngine.maxSinglePositionWeight * 100).round()}%；'
              '买入 100 股整数倍、T+1、佣金万2.5（最低5元）+ 卖出印花税万5。'
              '决策由你配置的大模型做出（当前模型：$modelLabel），每次会消耗少量 token。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey<String>('ai-sim-run-button'),
                onPressed: canRun ? () => unawaited(_runNow()) : null,
                icon: _running
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(_running ? 'AI 决策中…' : '立即让 AI 决策'),
              ),
            ),
            if (hint != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                hint,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: const Color(0xFFF57C00),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              '⚠️ 纯虚拟资金，仅用于验证 AI 选股与择时思路，不构成任何投资建议。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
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

  static String _signed(double value) {
    final safe = value.isFinite ? value : 0.0;
    return '${safe >= 0 ? '+' : ''}${safe.toStringAsFixed(2)}';
  }

  static String _signedYuan(double value) {
    final safe = value.isFinite ? value : 0.0;
    final sign = safe > 0 ? '+' : (safe < 0 ? '-' : '');
    return '$sign${_formatYuan(safe.abs())}';
  }

  /// Formats a yuan amount with thousands separators and two decimals.
  static String _formatYuan(double value) {
    final safe = value.isFinite ? value : 0.0;
    final negative = safe < 0;
    final fixed = safe.abs().toStringAsFixed(2);
    final parts = fixed.split('.');
    final integer = parts[0];
    final buffer = StringBuffer();
    for (var i = 0; i < integer.length; i++) {
      if (i > 0 && (integer.length - i) % 3 == 0) {
        buffer.write(',');
      }
      buffer.write(integer[i]);
    }
    return '${negative ? '-' : ''}$buffer.${parts[1]}';
  }

  static String _formatDateTime(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$month-$day $hour:$minute';
  }

  static String _timeLabel(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$month-$day $hour:$minute';
  }
}
