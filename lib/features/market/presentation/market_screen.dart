import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/eastmoney_market_client.dart';
import '../domain/market_models.dart';
import '../domain/sentiment_index.dart';
import 'research_report_sheet.dart';

final marketClientProvider = Provider<EastmoneyMarketClient>((ref) {
  return EastmoneyMarketClient();
});

/// 「市场」tab: sentiment dashboard (涨跌停家数 / 连板高度 / 炸板率 →
/// 0-100 情绪指数), limit-up ladder, dragon-tiger list and index money flow.
class MarketScreen extends ConsumerStatefulWidget {
  const MarketScreen({super.key});

  @override
  ConsumerState<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends ConsumerState<MarketScreen> {
  bool _loading = true;
  String? _error;

  LimitPool _ztPool = const LimitPool(date: '', totalCount: 0, stocks: []);
  LimitPool _dtPool = const LimitPool(date: '', totalCount: 0, stocks: []);
  LimitPool _zbPool = const LimitPool(date: '', totalCount: 0, stocks: []);
  List<AdvanceDecline> _advanceDecline = const <AdvanceDecline>[];
  List<DragonTigerEntry> _dragonTiger = const <DragonTigerEntry>[];
  List<IndexMoneyFlow> _indexFlows = const <IndexMoneyFlow>[];
  List<SectorFlow> _sectorFlows = const <SectorFlow>[];
  List<SectorFlow> _sectorHeat = const <SectorFlow>[];
  List<ResearchReport> _researchReports = const <ResearchReport>[];
  String _marketDate = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  /// Returns `yyyyMMdd` of the latest trading day that should have data.
  String _targetDate() {
    final now = DateTime.now();
    final isWeekday = now.weekday <= DateTime.friday;
    if (isWeekday && now.hour >= 9) {
      return _formatDate(now);
    }
    var day = now.subtract(const Duration(days: 1));
    while (day.weekday == DateTime.saturday || day.weekday == DateTime.sunday) {
      day = day.subtract(const Duration(days: 1));
    }
    return _formatDate(day);
  }

  static String _formatDate(DateTime day) =>
      '${day.year}${day.month.toString().padLeft(2, '0')}'
      '${day.day.toString().padLeft(2, '0')}';

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final client = ref.read(marketClientProvider);
    final date = _targetDate();
    try {
      final begin = DateTime.now().subtract(const Duration(days: 7));
      final beginTime =
          '${begin.year}-${begin.month.toString().padLeft(2, '0')}-'
          '${begin.day.toString().padLeft(2, '0')}';
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        client.fetchLimitUpPool(date),
        client.fetchLimitDownPool(date),
        client.fetchBreakPool(date),
        client.fetchAdvanceDecline(),
        client.fetchDragonTigerLatest(),
        client.fetchIndexMoneyFlow(),
        client.fetchSectorFlows(pageSize: 20, sortByInflow: true),
        client.fetchSectorFlows(pageSize: 100),
        client.fetchResearchReports(beginTime: beginTime, pageSize: 10),
      ]);
      if (!mounted) {
        return;
      }
      setState(() {
        _ztPool = results[0] as LimitPool;
        _dtPool = results[1] as LimitPool;
        _zbPool = results[2] as LimitPool;
        _advanceDecline = results[3] as List<AdvanceDecline>;
        _dragonTiger = results[4] as List<DragonTigerEntry>;
        _indexFlows = results[5] as List<IndexMoneyFlow>;
        _sectorFlows = results[6] as List<SectorFlow>;
        _sectorHeat = results[7] as List<SectorFlow>;
        _researchReports = results[8] as List<ResearchReport>;
        _marketDate = date;
        _loading = false;
        if (_ztPool.totalCount == 0 && _dtPool.totalCount == 0) {
          _error = '暂无当日涨停池数据(可能未到数据更新时间)';
        }
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '市场数据获取失败:$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var upTotal = 0;
    var downTotal = 0;
    for (final ad in _advanceDecline) {
      upTotal += ad.upCount;
      downTotal += ad.downCount;
    }
    final snapshot = buildSentimentSnapshot(
      limitUpCount: _ztPool.totalCount,
      limitDownCount: _dtPool.totalCount,
      breakCount: _zbPool.totalCount,
      maxConsecutiveBoards: _ztPool.maxConsecutiveBoards,
      upCount: upTotal,
      downCount: downTotal,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('市场脉搏'),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: <Widget>[
            if (_marketDate.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Text(
                  '数据日期:$_marketDate',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: CircularProgressIndicator()),
              ),
            _SentimentCard(snapshot: snapshot),
            _LimitUpLadderCard(pool: _ztPool),
            _SectorFlowCard(flows: _sectorFlows),
            _SectorHeatmapCard(flows: _sectorHeat),
            _DragonTigerCard(entries: _dragonTiger),
            _IndexFlowCard(flows: _indexFlows),
            _ResearchCard(reports: _researchReports),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Cards
// ---------------------------------------------------------------------------

class _SentimentCard extends StatelessWidget {
  const _SentimentCard({required this.snapshot});

  final SentimentSnapshot snapshot;

  static Color _scoreColor(int score) {
    if (score < 20) {
      return const Color(0xFF43A047);
    }
    if (score < 40) {
      return const Color(0xFF90A4AE);
    }
    if (score < 60) {
      return const Color(0xFFFB8C00);
    }
    return const Color(0xFFE53935);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = _scoreColor(snapshot.score);
    final adRatio = snapshot.advanceDeclineRatio;

    Widget metric(String label, String value) {
      return Expanded(
        child: Column(
          children: <Widget>[
            Text(
              value,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '市场情绪仪表盘',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 86,
                  height: 86,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: color.withValues(alpha: 0.12),
                    border: Border.all(color: color, width: 3),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '${snapshot.score}',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: color,
                          ),
                        ),
                        Text(
                          snapshot.tierLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          metric('涨停', '${snapshot.limitUpCount}'),
                          metric('跌停', '${snapshot.limitDownCount}'),
                          metric('炸板', '${snapshot.breakCount}'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          metric('连板高度', '${snapshot.maxConsecutiveBoards}板'),
                          metric(
                            '炸板率',
                            '${snapshot.breakRate.toStringAsFixed(0)}%',
                          ),
                          metric(
                            '涨跌比',
                            adRatio == null
                                ? '--'
                                : '${(adRatio * 100).toStringAsFixed(0)}%',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '情绪指数 = 涨停家数(30) + 连板高度(20) + 炸板率(15) + '
              '涨跌家数(20) + 跌停惩罚(15),仅作参考,不构成投资建议。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LimitUpLadderCard extends StatelessWidget {
  const _LimitUpLadderCard({required this.pool});

  final LimitPool pool;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stocks = [...pool.stocks]
      ..sort((a, b) => b.consecutiveBoards.compareTo(a.consecutiveBoards));
    final shown = stocks.take(15).toList();
    if (shown.isEmpty) {
      return const SizedBox.shrink();
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '涨停天梯(共 ${pool.totalCount} 只,按连板排序)',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (final stock in shown)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    if (stock.consecutiveBoards >= 2)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE53935).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '${stock.consecutiveBoards}连板',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: const Color(0xFFE53935),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      )
                    else
                      const SizedBox(width: 44),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${stock.name}(${stock.code})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    if (stock.industry.isNotEmpty)
                      Text(
                        stock.industry,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(width: 8),
                    Text(
                      '封单 ${_formatAmount(stock.sealAmount)}',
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

  static String _formatAmount(double value) {
    if (!value.isFinite || value == 0) {
      return '--';
    }
    if (value.abs() >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(1)}亿';
    }
    if (value.abs() >= 10000) {
      return '${(value / 10000).toStringAsFixed(0)}万';
    }
    return value.toStringAsFixed(0);
  }
}

class _DragonTigerCard extends StatelessWidget {
  const _DragonTigerCard({required this.entries});

  final List<DragonTigerEntry> entries;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (entries.isEmpty) {
      return const SizedBox.shrink();
    }
    final latestDate = entries.first.tradeDate;
    final shown = entries.where((e) => e.tradeDate == latestDate).take(15).toList();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '龙虎榜($latestDate)',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (final entry in shown)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      flex: 3,
                      child: Text(
                        '${entry.name}(${entry.code})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    Expanded(
                      flex: 4,
                      child: Text(
                        entry.explain.isEmpty ? '--' : entry.explain,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${entry.netAmount >= 0 ? '+' : ''}'
                      '${_formatAmount(entry.netAmount.abs())}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: entry.netAmount >= 0
                            ? const Color(0xFFE53935)
                            : const Color(0xFF43A047),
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

class _IndexFlowCard extends StatelessWidget {
  const _IndexFlowCard({required this.flows});

  final List<IndexMoneyFlow> flows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (flows.isEmpty) {
      return Card(
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '大盘主力资金',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '暂无数据(数据源限流或非交易时段)',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '大盘主力资金',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (final flow in flows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    Text(flow.indexName, style: theme.textTheme.bodyMedium),
                    const SizedBox(width: 12),
                    Text(
                      '${flow.mainNetInflow >= 0 ? '+' : ''}'
                      '${_formatAmount(flow.mainNetInflow.abs())}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: flow.mainNetInflow >= 0
                            ? const Color(0xFFE53935)
                            : const Color(0xFF43A047),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${flow.mainNetPct >= 0 ? '+' : ''}'
                      '${flow.mainNetPct.toStringAsFixed(2)}%',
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

// ---------------------------------------------------------------------------
// Sector flow ranking / rotation heatmap / research reports
// ---------------------------------------------------------------------------

/// Top industry sectors by main-force net inflow.
class _SectorFlowCard extends StatelessWidget {
  const _SectorFlowCard({required this.flows});

  final List<SectorFlow> flows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (flows.isEmpty) {
      return Card(
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '板块资金流排行',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '暂无数据(数据源限流或非交易时段)',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final shown = flows.take(10).toList();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '板块资金流排行(主力净流入 TOP10)',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < shown.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 20,
                      child: Text(
                        '${i + 1}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: i < 3
                              ? const Color(0xFFE53935)
                              : theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        shown[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    Text(
                      '${shown[i].changePct >= 0 ? '+' : ''}'
                      '${shown[i].changePct.toStringAsFixed(2)}%',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: shown[i].changePct >= 0
                            ? const Color(0xFFE53935)
                            : const Color(0xFF43A047),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${shown[i].mainNetInflow >= 0 ? '+' : ''}'
                      '${_formatAmount(shown[i].mainNetInflow.abs())}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: shown[i].mainNetInflow >= 0
                            ? const Color(0xFFE53935)
                            : const Color(0xFF43A047),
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

  static String _formatAmount(double value) {
    if (!value.isFinite || value == 0) {
      return '--';
    }
    if (value.abs() >= 100000000) {
      return '${(value / 100000000).toStringAsFixed(1)}亿';
    }
    if (value.abs() >= 10000) {
      return '${(value / 10000).toStringAsFixed(0)}万';
    }
    return value.toStringAsFixed(0);
  }
}

/// Sector rotation heatmap: leading (领涨) and lagging (领跌) sectors as
/// color-intensity tiles, red = up, green = down.
class _SectorHeatmapCard extends StatelessWidget {
  const _SectorHeatmapCard({required this.flows});

  final List<SectorFlow> flows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (flows.isEmpty) {
      return const SizedBox.shrink();
    }
    final sorted = [...flows]..sort((a, b) => b.changePct.compareTo(a.changePct));
    final leaders = sorted.take(12).toList();
    final laggards = sorted.length > 12
        ? sorted.sublist(sorted.length - 8).reversed.toList()
        : const <SectorFlow>[];

    Widget tile(SectorFlow flow) {
      final up = flow.changePct >= 0;
      final base = up ? const Color(0xFFE53935) : const Color(0xFF43A047);
      final magnitude =
          (flow.changePct.abs() / 5).clamp(0.08, 0.9).toDouble();
      return Container(
        width: 104,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: base.withValues(alpha: magnitude * 0.55),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              flow.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${flow.changePct >= 0 ? '+' : ''}'
              '${flow.changePct.toStringAsFixed(2)}%',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '板块轮动热力图',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '领涨板块',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[for (final flow in leaders) tile(flow)],
            ),
            if (laggards.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                '领跌板块',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[for (final flow in laggards) tile(flow)],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Latest research reports; tapping opens the reading sheet with the full
/// text and an AI summary button.
class _ResearchCard extends StatelessWidget {
  const _ResearchCard({required this.reports});

  final List<ResearchReport> reports;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (reports.isEmpty) {
      return const SizedBox.shrink();
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '最新研报',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (final report in reports.take(10))
              InkWell(
                onTap: () => showResearchReportSheet(context, report),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          report.ratingName.isEmpty ? '研报' : report.ratingName,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              report.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${report.stockName}(${report.stockCode}) · '
                              '${report.orgName}'
                              '${report.publishDate.isEmpty ? '' : ' · ${report.publishDate.split(' ').first}'}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right, size: 18),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
