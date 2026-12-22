import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/speech_service.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show llmSettingsRepositoryProvider;
import '../../portfolio/domain/kline_bar.dart';
import '../../portfolio/domain/quote.dart';
import '../../portfolio/presentation/portfolio_screen.dart'
    show appDatabaseProvider;
import '../data/kline_analysis_cache_repository.dart';
import '../data/kline_analysis_service.dart';
import '../domain/kline_pattern_analyzer.dart';

/// Bottom sheet with the beginner-friendly K-line analysis report.
///
/// The local pattern engine runs synchronously; the AI plain-language
/// translation (when an API key is configured) replaces the offline template
/// summary as soon as it arrives, and is cached per stock so reopening the
/// sheet does not regenerate it (a refresh button regenerates on demand).
Future<void> showKlineAnalysisSheet(
  BuildContext context, {
  required String fullSymbol,
  required String name,
  required String code,
  required List<KlineBar> bars,
  StockQuote? quote,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.4,
      maxChildSize: 0.94,
      builder: (context, scrollController) => _KlineAnalysisSheet(
        fullSymbol: fullSymbol,
        name: name,
        code: code,
        bars: bars,
        quote: quote,
        scrollController: scrollController,
      ),
    ),
  );
}

class _KlineAnalysisSheet extends ConsumerStatefulWidget {
  const _KlineAnalysisSheet({
    required this.fullSymbol,
    required this.name,
    required this.code,
    required this.bars,
    required this.quote,
    required this.scrollController,
  });

  final String fullSymbol;
  final String name;
  final String code;
  final List<KlineBar> bars;
  final StockQuote? quote;
  final ScrollController scrollController;

  @override
  ConsumerState<_KlineAnalysisSheet> createState() =>
      _KlineAnalysisSheetState();
}

class _KlineAnalysisSheetState extends ConsumerState<_KlineAnalysisSheet> {
  late final KlineAnalysisResult _result;
  late final String _todayLine;
  String? _aiSummary;
  bool _aiLoading = true;
  DateTime? _generatedAt;
  final SpeechService _speech = SpeechService();

  @override
  void initState() {
    super.initState();
    _result = KlinePatternAnalyzer.analyze(widget.bars);
    _todayLine = _buildTodayLine();
    _loadAiSummary();
  }

  String _buildTodayLine() {
    final bars = widget.bars;
    final quote = widget.quote;
    if (bars.isEmpty) {
      return '暂无 K 线数据';
    }
    final last = bars.last;
    final previous = bars.length > 1 ? bars[bars.length - 2] : null;
    final changePct = quote != null && quote.currentPrice > 0
        ? quote.changePercent
        : (previous == null || previous.close <= 0
            ? null
            : (last.close - previous.close) / previous.close * 100);
    final kind = previous == null || last.close == previous.close
        ? '十字星'
        : last.close > previous.close
        ? '阳线'
        : '阴线';
    final ma20 = _result.ma20;
    final position = ma20 == null
        ? ''
        : last.close > ma20
        ? ',位于 20 日均线(${ma20.toStringAsFixed(2)})上方'
        : last.close < ma20
        ? ',位于 20 日均线(${ma20.toStringAsFixed(2)})下方'
        : ',贴着 20 日均线';
    return '今天收出一根$kind'
        '${changePct == null ? '' : ',涨跌幅 ${changePct >= 0 ? '+' : ''}${changePct.toStringAsFixed(2)}%'}'
        '$position。';
  }

  Future<void> _loadAiSummary() async {
    // 1. A cached AI summary is shown as-is (with its generation date); the
    //    user can regenerate it via the refresh button.
    final cacheRepository = KlineAnalysisCacheRepository(
      ref.read(appDatabaseProvider),
    );
    try {
      final cached = await cacheRepository.get(widget.fullSymbol);
      if (cached != null && mounted) {
        setState(() {
          _aiSummary = cached['content'] as String? ?? '';
          _generatedAt = DateTime.fromMillisecondsSinceEpoch(
            (cached['generated_at'] as num).toInt(),
          );
          _aiLoading = false;
        });
        return;
      }
    } catch (error, stackTrace) {
      debugPrint('KlineAnalysisSheet: cache read failed: '
          '$error\n$stackTrace');
    }
    await _generateAndSave(cacheRepository);
  }

  /// Generates a fresh AI summary (when an API key is configured) and
  /// persists it. Keeps the previous summary on failure.
  Future<void> _generateAndSave(KlineAnalysisCacheRepository cacheRepository) async {
    String? summary;
    String? modelUsed;
    try {
      final settings = ref.read(llmSettingsRepositoryProvider);
      final provider = await settings.getActiveProviderConfig();
      final apiKey = await settings.getApiKey(provider.id);
      if (apiKey != null && apiKey.trim().isNotEmpty) {
        summary = await KlineAnalysisService().explainWithAi(
          provider: provider,
          apiKey: apiKey.trim(),
          name: widget.name,
          code: widget.code,
          result: _result,
          todayLine: _todayLine,
        );
        modelUsed = provider.modelName;
      }
    } catch (_) {
      summary = null;
    }
    final generatedAt = DateTime.now();
    if (summary != null) {
      try {
        await cacheRepository.upsert(
          fullSymbol: widget.fullSymbol,
          name: widget.name,
          content: summary,
          modelUsed: modelUsed,
          generatedAt: generatedAt,
        );
      } catch (error, stackTrace) {
        debugPrint('KlineAnalysisSheet: cache write failed: '
            '$error\n$stackTrace');
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      if (summary != null) {
        _aiSummary = summary;
        _generatedAt = generatedAt;
      }
      _aiLoading = false;
    });
  }

  Future<void> _regenerate() async {
    if (_aiLoading) {
      return;
    }
    setState(() => _aiLoading = true);
    final cacheRepository = KlineAnalysisCacheRepository(
      ref.read(appDatabaseProvider),
    );
    await _generateAndSave(cacheRepository);
    if (mounted && _aiSummary == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('刷新失败:未能生成 AI 解读(请检查 API Key 与网络)')),
      );
    }
  }

  /// Reads the whole report aloud (today line + findings + summary).
  void _speakReport() {
    final buffer = StringBuffer();
    buffer.writeln(_todayLine);
    for (final finding in _result.findings) {
      buffer.writeln('${finding.name}。${finding.plainTalk}');
    }
    final summary = _aiSummary ??
        KlineAnalysisService.buildLocalSummary(
          result: _result,
          todayLine: _todayLine,
        );
    buffer.writeln(summary);
    unawaited(_speech.speak(buffer.toString()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    final summary = _aiSummary ??
        KlineAnalysisService.buildLocalSummary(
          result: result,
          todayLine: _todayLine,
        );

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      ),
      child: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: <Widget>[
                Icon(Icons.lightbulb_outline, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '小白看K线 · ${widget.name}(${widget.code})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: _speech.speaking,
                  builder: (context, isSpeaking, _) => IconButton(
                    tooltip: isSpeaking ? '停止朗读' : '朗读解读',
                    onPressed: isSpeaking
                        ? () => unawaited(_speech.stop())
                        : _speakReport,
                    icon: Icon(
                      isSpeaking
                          ? Icons.stop_circle_outlined
                          : Icons.volume_up_outlined,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: widget.scrollController,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: <Widget>[
                // ---- 今日 K 线 ----
                _card(
                  theme,
                  title: '今日 K 线',
                  child: Text(_todayLine, style: theme.textTheme.bodyMedium),
                ),
                // ---- 识别到的信号 ----
                _card(
                  theme,
                  title: result.findings.isEmpty
                      ? '识别到的信号'
                      : '识别到的信号(${result.findings.length})',
                  child: result.findings.isEmpty
                      ? Text(
                          '最近没有识别出特别典型的 K 线形态或指标信号,走势比较平淡。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            for (final finding in result.findings)
                              _FindingTile(finding: finding),
                          ],
                        ),
                ),
                // ---- 均线与参考位 ----
                _card(
                  theme,
                  title: '均线与参考位',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'MA5 ${_fmt(result.ma5)} · MA10 ${_fmt(result.ma10)} · '
                        'MA20 ${_fmt(result.ma20)} · MA60 ${_fmt(result.ma60)}',
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '近20日压力位 ${_fmt(result.resistance20d)} · '
                        '支撑位 ${_fmt(result.support20d)}'
                        '${result.volumeRatio == null ? '' : ' · 今日量能为近5日均量的 ${result.volumeRatio!.toStringAsFixed(1)} 倍'}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                // ---- 白话解读 ----
                _card(
                  theme,
                  title: _aiSummary != null ? 'AI 白话解读' : '白话解读',
                  trailing: _aiLoading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : _aiSummary == null
                      ? Text(
                          '本地模板',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              _generatedAt == null
                                  ? 'AI 生成'
                                  : '生成于 ${_formatDateTime(_generatedAt!)}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            IconButton(
                              tooltip: '重新生成',
                              visualDensity: VisualDensity.compact,
                              onPressed: _regenerate,
                              icon: const Icon(Icons.refresh, size: 18),
                            ),
                          ],
                        ),
                  child: Text(summary, style: theme.textTheme.bodyMedium),
                ),
                // ---- 免责 ----
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    '⚠️ 以上为技术形态的科普解读,仅供学习参考,不构成投资建议。'
                    '形态是概率不是保证,请结合基本面与风险承受能力决策。',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(
    ThemeData theme, {
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }

  static String _fmt(double? value) {
    if (value == null || !value.isFinite) {
      return '--';
    }
    return value.toStringAsFixed(2);
  }

  static String _formatDateTime(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$month-$day $hour:$minute';
  }
}

class _FindingTile extends StatelessWidget {
  const _FindingTile({required this.finding});

  final KlineFinding finding;

  static const Color _bullishColor = Color(0xFFE53935);
  static const Color _bearishColor = Color(0xFF43A047);
  static const Color _neutralColor = Color(0xFF757575);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = switch (finding.direction) {
      FindingDirection.bullish => _bullishColor,
      FindingDirection.bearish => _bearishColor,
      FindingDirection.neutral => _neutralColor,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  finding.name,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${finding.directionLabel} · ${finding.categoryLabel}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(finding.plainTalk, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
