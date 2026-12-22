import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../portfolio/presentation/portfolio_screen.dart'
    show portfolioRepositoryProvider;

/// History of monitor alerts persisted by [PortfolioRepository.insertAlertLog]
/// (最近 50 条), newest first.
class AlertHistoryScreen extends ConsumerWidget {
  const AlertHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('预警记录')),
      body: FutureBuilder<List<Map<String, Object?>>>(
        future: ref.read(portfolioRepositoryProvider).getAlertLogs(limit: 50),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final logs = snapshot.data ?? const <Map<String, Object?>>[];
          if (logs.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.notifications_none,
                    size: 48,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  const Text('暂无预警记录'),
                  const SizedBox(height: 4),
                  Text(
                    '触发急涨急跌、日内波动或止盈止损时,预警会记录在这里',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
            itemCount: logs.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) => _AlertTile(log: logs[index]),
          );
        },
      ),
    );
  }
}

class _AlertTile extends StatelessWidget {
  const _AlertTile({required this.log});

  final Map<String, Object?> log;

  static final DateFormat _timeFormat = DateFormat('yyyy-MM-dd HH:mm');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = log['name'] as String? ?? '';
    final symbol = log['full_symbol'] as String? ?? '';
    final alertType = log['alert_type'] as String? ?? '';
    final message = log['message'] as String? ?? '';
    final tier = log['tier'];
    final createdAt = log['created_at'];

    final tierColor = switch (tier) {
      1 => const Color(0xFFFB8C00),
      2 => const Color(0xFFE53935),
      _ => theme.colorScheme.onSurfaceVariant,
    };

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: tierColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    alertType,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: tierColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    symbol.isEmpty ? '' : '$name($symbol)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  createdAt is num
                      ? _timeFormat.format(
                          DateTime.fromMillisecondsSinceEpoch(
                            createdAt.toInt(),
                          ),
                        )
                      : '',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (message.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(message, style: theme.textTheme.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}
