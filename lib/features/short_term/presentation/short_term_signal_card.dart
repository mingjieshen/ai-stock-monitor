import 'package:material_ui/material_ui.dart';

import '../domain/short_term_signal.dart';

/// Signal chip color. A-share convention: red = bullish, green = bearish.
Color signalColor(ShortTermSignalType type) {
  switch (type) {
    case ShortTermSignalType.trialEntry:
      return const Color(0xFFD32F2F);
    case ShortTermSignalType.noChase:
      return const Color(0xFF2E7D32);
    case ShortTermSignalType.oversoldBounceWatch:
      return const Color(0xFFF57C00);
    case ShortTermSignalType.neutral:
      return const Color(0xFF757575);
  }
}

/// Card shown while the signal is being computed.
class ShortTermSignalLoadingCard extends StatelessWidget {
  const ShortTermSignalLoadingCard({super.key});

  @override
  Widget build(BuildContext context) {
    return const Card(
      child: Padding(
        padding: EdgeInsets.all(20),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Text('短线信号计算中…'),
          ],
        ),
      ),
    );
  }
}

/// Card shown when there is not enough K-line history for a signal.
class ShortTermSignalUnavailableCard extends StatelessWidget {
  const ShortTermSignalUnavailableCard({super.key});

  @override
  Widget build(BuildContext context) {
    return const Card(
      child: Padding(
        padding: EdgeInsets.all(20),
        child: Text('K线数据不足，暂无法计算短线信号'),
      ),
    );
  }
}

/// The short-term signal card: current signal, support/resistance levels,
/// and the stock's own historical hit rate for that signal.
class ShortTermSignalCard extends StatelessWidget {
  const ShortTermSignalCard({super.key, required this.result});

  final ShortTermSignalResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final color = signalColor(result.type);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    result.title,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  '现价 ${result.close.toStringAsFixed(2)}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: neutral,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(result.description, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                _LevelStat(
                  label: '支撑位',
                  value: result.support,
                  color: const Color(0xFF2E7D32),
                ),
                _LevelStat(
                  label: 'MA20',
                  value: result.ma20,
                  color: neutral,
                ),
                _LevelStat(
                  label: '压力位',
                  value: result.resistance,
                  color: const Color(0xFFD32F2F),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),
            _buildHitRate(theme),
            const SizedBox(height: 10),
            Text(
              '⚠️ 历史胜率不代表未来收益；以上为技术面参考，不构成投资建议。'
              '短线交易请控制仓位、严格执行止损。',
              style: theme.textTheme.bodySmall?.copyWith(color: neutral),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHitRate(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final hitRate = result.hitRate;
    if (hitRate == null) {
      return Text(
        '历史回测：该信号在近期K线中出现次数不足，暂不显示胜率。',
        style: theme.textTheme.bodySmall?.copyWith(color: neutral),
      );
    }
    final avg = hitRate.avgReturnPct;
    final avgText = '${avg >= 0 ? '+' : ''}${avg.toStringAsFixed(2)}%';
    return Text(
      '历史回测（近${hitRate.barsScanned}个交易日）：'
      '该信号出现 ${hitRate.occurrences} 次，'
      '${hitRate.horizonDays}日后上涨 ${hitRate.wins} 次'
      '（胜率 ${hitRate.winRatePct.toStringAsFixed(1)}%），'
      '平均 $avgText（已扣约0.15%交易成本）',
      style: theme.textTheme.bodySmall?.copyWith(color: neutral),
    );
  }
}

class _LevelStat extends StatelessWidget {
  const _LevelStat({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value.toStringAsFixed(2),
            style: theme.textTheme.titleMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
