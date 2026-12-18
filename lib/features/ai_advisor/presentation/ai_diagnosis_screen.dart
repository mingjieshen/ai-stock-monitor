import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../portfolio/domain/quote.dart';
import '../../portfolio/presentation/portfolio_screen.dart';
import '../data/market_news_client.dart';
import '../data/openai_compatible_client.dart';
import '../domain/diagnosis_report.dart';
import '../domain/llm_provider_config.dart';
import 'settings_screen.dart';

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

/// Market news client used to gather today's headlines for the diagnosis.
final marketNewsClientProvider = Provider<MarketNewsClient>((ref) {
  return MarketNewsClient();
});

/// OpenAI-compatible BYOK client used to run the daily diagnosis.
final openAiCompatibleClientProvider = Provider<OpenAiCompatibleClient>((ref) {
  return OpenAiCompatibleClient();
});

// ---------------------------------------------------------------------------
// State & notifier
// ---------------------------------------------------------------------------

/// UI state for the AI diagnosis tab.
class AiDiagnosisState {
  const AiDiagnosisState({
    this.report,
    this.isGenerating = false,
    this.progressMessage,
    this.noticeMessage,
    this.errorMessage,
  });

  /// Latest diagnosis report (either loaded from `ai_reports` or freshly
  /// generated).
  final DiagnosisReport? report;

  /// Whether a diagnosis generation is currently in flight.
  final bool isGenerating;

  /// Human-readable progress step shown while [isGenerating] is true.
  final String? progressMessage;

  /// Friendly non-error notice, e.g. no holdings or no API key configured.
  final String? noticeMessage;

  /// Readable error description; never a raw exception dump.
  final String? errorMessage;
}

/// Orchestrates the daily diagnosis data flow:
/// holdings → quotes → 30-day K-line summaries → news → LLM → persist.
class AiDiagnosisNotifier extends AsyncNotifier<AiDiagnosisState> {
  static final DateFormat _reportDateFormat = DateFormat('yyyy-MM-dd');

  bool _isGenerating = false;

  @override
  Future<AiDiagnosisState> build() async {
    try {
      final repository = ref.watch(portfolioRepositoryProvider);
      final rows = await repository.getAiReports(limit: 1);
      if (rows.isEmpty) {
        return const AiDiagnosisState();
      }
      final report = decodeDiagnosisReportRow(rows.first);
      if (report == null) {
        return const AiDiagnosisState();
      }
      if (_isDegraded(report)) {
        return AiDiagnosisState(errorMessage: _errorText(report));
      }
      return AiDiagnosisState(report: report);
    } catch (error, stackTrace) {
      debugPrint(
        'AiDiagnosisNotifier: loading history failed: $error\n$stackTrace',
      );
      return const AiDiagnosisState(errorMessage: '读取历史诊断记录失败，可点击按钮重新生成');
    }
  }

  void _emit(AiDiagnosisState next) {
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(next);
  }

  /// Runs the full diagnosis pipeline and persists successful reports.
  ///
  /// Never throws: every failure is turned into a readable message while
  /// keeping any previous report visible.
  Future<void> generate() async {
    if (_isGenerating) {
      return;
    }
    _isGenerating = true;
    final previousReport = state.value?.report;

    _emit(
      AiDiagnosisState(
        report: previousReport,
        isGenerating: true,
        progressMessage: '正在读取持仓数据…',
      ),
    );

    try {
      final repository = ref.read(portfolioRepositoryProvider);
      final holdings = await repository.getAllHoldings();
      if (holdings.isEmpty) {
        _emit(
          AiDiagnosisState(report: previousReport, noticeMessage: '请先添加持仓'),
        );
        return;
      }

      final settingsRepository = ref.read(llmSettingsRepositoryProvider);
      final provider = await settingsRepository.getActiveProviderConfig();
      final apiKey = await settingsRepository.getApiKey(provider.id);
      if (apiKey == null || apiKey.trim().isEmpty) {
        _emit(
          AiDiagnosisState(
            report: previousReport,
            noticeMessage: '请先在设置页配置 API Key',
          ),
        );
        return;
      }
      if (provider.baseUrl.trim().isEmpty ||
          provider.modelName.trim().isEmpty) {
        _emit(
          AiDiagnosisState(
            report: previousReport,
            noticeMessage: '请先在设置页完善自定义 Base URL 与模型名称',
          ),
        );
        return;
      }

      _emit(
        AiDiagnosisState(
          report: previousReport,
          isGenerating: true,
          progressMessage: '正在获取实时行情…',
        ),
      );
      Map<String, StockQuote> quotes = const <String, StockQuote>{};
      try {
        quotes = await ref.read(quotesProvider.future);
      } catch (error, stackTrace) {
        debugPrint('AiDiagnosisNotifier: quotes failed: $error\n$stackTrace');
        quotes = const <String, StockQuote>{};
      }

      _emit(
        AiDiagnosisState(
          report: previousReport,
          isGenerating: true,
          progressMessage: '正在获取 30 日 K 线摘要…',
        ),
      );
      final quoteClient = ref.read(quoteClientProvider);
      final klineResults = await Future.wait<MapEntry<String, KlineSummary?>>(
        holdings.map((holding) async {
          try {
            final summary = await quoteClient.fetch30DayKlineSummary(
              holding.fullSymbol,
            );
            return MapEntry<String, KlineSummary?>(holding.fullSymbol, summary);
          } catch (error, stackTrace) {
            debugPrint(
              'AiDiagnosisNotifier: kline failed for '
              '${holding.fullSymbol}: $error\n$stackTrace',
            );
            return MapEntry<String, KlineSummary?>(holding.fullSymbol, null);
          }
        }),
      );
      final klines = <String, KlineSummary>{};
      for (final entry in klineResults) {
        final summary = entry.value;
        if (summary != null) {
          klines[entry.key] = summary;
        }
      }

      _emit(
        AiDiagnosisState(
          report: previousReport,
          isGenerating: true,
          progressMessage: '正在获取今日关联快讯…',
        ),
      );
      List<String> latestNews;
      try {
        latestNews = await ref
            .read(marketNewsClientProvider)
            .fetchLatestNews(holdings);
      } catch (error, stackTrace) {
        debugPrint('AiDiagnosisNotifier: news failed: $error\n$stackTrace');
        latestNews = const <String>[];
      }

      _emit(
        AiDiagnosisState(
          report: previousReport,
          isGenerating: true,
          progressMessage: '正在调用 ${provider.displayName} 生成诊断…',
        ),
      );
      final report = await ref
          .read(openAiCompatibleClientProvider)
          .runDailyDiagnosis(
            provider: provider,
            apiKey: apiKey.trim(),
            holdings: holdings,
            quotes: quotes,
            klines: klines,
            latestNews: latestNews,
          );

      if (_isDegraded(report)) {
        _emit(
          AiDiagnosisState(
            report: previousReport,
            errorMessage: _errorText(report),
          ),
        );
        return;
      }

      try {
        await repository.insertAiReport(
          reportDate: _reportDateFormat.format(report.generatedAt),
          modelUsed: report.modelUsed,
          riskLevel: report.riskLevel,
          riskScore: report.riskScore,
          content: encodeDiagnosisReportContent(report),
          generatedAt: report.generatedAt,
        );
      } catch (error, stackTrace) {
        debugPrint(
          'AiDiagnosisNotifier: insertAiReport failed: $error\n$stackTrace',
        );
      }

      _emit(AiDiagnosisState(report: report));
    } catch (error, stackTrace) {
      debugPrint('AiDiagnosisNotifier: generate failed: $error\n$stackTrace');
      _emit(
        AiDiagnosisState(
          report: previousReport,
          errorMessage: '生成诊断失败：${_describeError(error)}',
        ),
      );
    } finally {
      _isGenerating = false;
    }
  }
}

final aiDiagnosisProvider =
    AsyncNotifierProvider<AiDiagnosisNotifier, AiDiagnosisState>(
      AiDiagnosisNotifier.new,
    );

// ---------------------------------------------------------------------------
// Report persistence helpers
// ---------------------------------------------------------------------------

/// Serializes [report] into the JSON stored in `ai_reports.content`.
String encodeDiagnosisReportContent(DiagnosisReport report) {
  return jsonEncode(<String, Object?>{
    'riskLevel': report.riskLevel,
    'riskScore': report.riskScore,
    'portfolioSummary': report.portfolioSummary,
    'newsImpacts': report.newsImpacts,
    'holdingAdvices': <Map<String, String>>[
      for (final advice in report.holdingAdvices)
        <String, String>{
          'symbol': advice.symbol,
          'name': advice.name,
          'action': advice.action,
          'reason': advice.reason,
        },
    ],
    'generatedAt': report.generatedAt.toIso8601String(),
    'modelUsed': report.modelUsed,
    if (report.rawContent != null) 'rawContent': report.rawContent,
  });
}

/// Rebuilds a [DiagnosisReport] from an `ai_reports` row written by
/// [encodeDiagnosisReportContent].
///
/// Tolerates plain-text `content` (shown as the portfolio summary) and
/// malformed JSON, returning `null` only when the row has no usable data.
DiagnosisReport? decodeDiagnosisReportRow(Map<String, Object?> row) {
  final generatedAtRaw = row['generated_at'];
  final rowGeneratedAt = generatedAtRaw is num
      ? DateTime.fromMillisecondsSinceEpoch(generatedAtRaw.toInt())
      : DateTime.now();
  final rowModelUsed = _asText(row['model_used']);
  final rawRiskLevel = _asText(row['risk_level']);
  final rowRiskLevel = rawRiskLevel.isEmpty ? '未知' : rawRiskLevel;
  final rowRiskScore = _asInt(row['risk_score'], -1);
  final content = _asText(row['content']);

  if (content.isNotEmpty) {
    try {
      final decoded = jsonDecode(content);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        final riskLevel = _asText(map['riskLevel']);
        final riskScore = _asInt(map['riskScore'], rowRiskScore);
        final summary = _asText(map['portfolioSummary']);
        final newsImpacts = _asStringList(map['newsImpacts']);
        final advices = _asHoldingAdvices(map['holdingAdvices']);
        final generatedAt = _asDateTime(map['generatedAt']) ?? rowGeneratedAt;
        final modelUsed = _asText(map['modelUsed']);
        final rawContent = map['rawContent'] is String
            ? map['rawContent'] as String
            : null;
        final hasStructuredFields =
            riskLevel.isNotEmpty ||
            summary.isNotEmpty ||
            newsImpacts.isNotEmpty ||
            advices.isNotEmpty ||
            riskScore >= 0;
        if (hasStructuredFields) {
          return DiagnosisReport(
            riskLevel: riskLevel.isEmpty ? rowRiskLevel : riskLevel,
            riskScore: riskScore,
            portfolioSummary: summary,
            newsImpacts: newsImpacts,
            holdingAdvices: advices,
            generatedAt: generatedAt,
            modelUsed: modelUsed.isEmpty ? rowModelUsed : modelUsed,
            rawContent: rawContent,
          );
        }
      }
    } catch (_) {
      // Not JSON; fall through to plain-text handling.
    }
  }

  if (content.isEmpty &&
      rowRiskLevel == '未知' &&
      rowRiskScore < 0 &&
      rowModelUsed.isEmpty) {
    return null;
  }
  return DiagnosisReport(
    riskLevel: rowRiskLevel,
    riskScore: rowRiskScore,
    portfolioSummary: content,
    newsImpacts: const <String>[],
    holdingAdvices: const <HoldingAdvice>[],
    generatedAt: rowGeneratedAt,
    modelUsed: rowModelUsed,
  );
}

bool _isDegraded(DiagnosisReport report) {
  return report.riskLevel == '未知' && report.riskScore < 0;
}

String _errorText(DiagnosisReport report) {
  var message = report.portfolioSummary.trim();
  if (message.isEmpty) {
    message = report.rawContent?.trim() ?? '';
  }
  if (message.isEmpty) {
    return '大模型诊断失败，请稍后重试';
  }
  if (message.length > 300) {
    message = '${message.substring(0, 300)}…';
  }
  return '诊断失败：$message';
}

String _describeError(Object error) {
  var text = error.toString().trim();
  if (text.isEmpty) {
    return '未知错误';
  }
  text = text.replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9._\-]+'), 'Bearer ***');
  if (text.length > 160) {
    text = '${text.substring(0, 160)}…';
  }
  return text;
}

String _asText(Object? value) {
  if (value is String) {
    return value.trim();
  }
  if (value is num || value is bool) {
    return value.toString();
  }
  return '';
}

int _asInt(Object? value, int fallback) {
  if (value is num && value.isFinite) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? fallback;
  }
  return fallback;
}

DateTime? _asDateTime(Object? value) {
  if (value is String) {
    return DateTime.tryParse(value.trim());
  }
  return null;
}

List<String> _asStringList(Object? value) {
  if (value is! List) {
    return const <String>[];
  }
  final result = <String>[];
  for (final item in value) {
    final text = _asText(item);
    if (text.isNotEmpty) {
      result.add(text);
    }
  }
  return result;
}

List<HoldingAdvice> _asHoldingAdvices(Object? value) {
  if (value is! List) {
    return const <HoldingAdvice>[];
  }
  final result = <HoldingAdvice>[];
  for (final item in value) {
    if (item is! Map) {
      continue;
    }
    final symbol = _asText(item['symbol']);
    final name = _asText(item['name']);
    final action = _asText(item['action']);
    final reason = _asText(item['reason']);
    if (symbol.isEmpty && name.isEmpty && action.isEmpty && reason.isEmpty) {
      continue;
    }
    result.add(
      HoldingAdvice(symbol: symbol, name: name, action: action, reason: reason),
    );
  }
  return result;
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// Tab 2: daily AI portfolio diagnosis with risk badge, news impacts and
/// per-holding action advice cards.
class AiDiagnosisScreen extends ConsumerWidget {
  const AiDiagnosisScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final diagnosisAsync = ref.watch(aiDiagnosisProvider);
    final activeProviderAsync = ref.watch(activeLlmProviderProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('AI诊断')),
      body: diagnosisAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stackTrace) => _CenteredError(
          message: '加载 AI 诊断失败，请稍后重试',
          onRetry: () => ref.invalidate(aiDiagnosisProvider),
        ),
        data: (state) =>
            _buildContent(context, ref, state, activeProviderAsync),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    WidgetRef ref,
    AiDiagnosisState state,
    AsyncValue<LlmProviderConfig> activeProviderAsync,
  ) {
    final isGenerating = state.isGenerating;
    final modelLabel = _formatModelLabel(
      activeProviderAsync.value,
      activeProviderAsync.isLoading,
    );
    final report = state.report;

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 32),
      children: <Widget>[
        _HeaderCard(
          modelLabel: modelLabel,
          isGenerating: isGenerating,
          progressMessage: state.progressMessage,
          onGenerate: isGenerating
              ? null
              : () => ref.read(aiDiagnosisProvider.notifier).generate(),
        ),
        if (state.noticeMessage != null)
          _MessageBanner(message: state.noticeMessage!, isError: false),
        if (state.errorMessage != null)
          _MessageBanner(message: state.errorMessage!, isError: true),
        const SizedBox(height: 4),
        if (report != null) ...<Widget>[
          _RiskCard(report: report),
          const SizedBox(height: 8),
          _NewsCard(newsImpacts: report.newsImpacts),
          const SizedBox(height: 4),
          _HoldingAdvicesSection(advices: report.holdingAdvices),
        ] else
          _EmptyReportCard(isGenerating: isGenerating),
      ],
    );
  }

  static String _formatModelLabel(LlmProviderConfig? config, bool isLoading) {
    if (config == null) {
      return isLoading ? '加载中…' : '未配置大模型';
    }
    final model = config.modelName.trim();
    if (model.isEmpty) {
      return '${config.displayName}（未配置模型）';
    }
    return '${config.displayName} · $model';
  }
}

// ---------------------------------------------------------------------------
// Risk badge / score helpers
// ---------------------------------------------------------------------------

const Color _riskLowColor = Color(0xFF2E7D32);
const Color _riskMediumColor = Color(0xFFF9A825);
const Color _riskHighColor = Color(0xFFC62828);
const Color _riskUnknownColor = Color(0xFF757575);

/// Maps a risk level label to green (低) / yellow (中等) / red (高).
Color _riskColor(String riskLevel) {
  final level = riskLevel.trim();
  if (level.isEmpty || level.contains('未知')) {
    return _riskUnknownColor;
  }
  if (level.contains('高')) {
    return _riskHighColor;
  }
  if (level.contains('低')) {
    return _riskLowColor;
  }
  return _riskMediumColor;
}

Color _riskForeground(String riskLevel) {
  return _riskColor(riskLevel) == _riskMediumColor
      ? const Color(0xFF212121)
      : Colors.white;
}

Color _adviceColor(String action) {
  final value = action.trim();
  if (value.contains('加仓')) {
    return const Color(0xFFD32F2F);
  }
  if (value.contains('减仓') || value.contains('清仓')) {
    return const Color(0xFF2E7D32);
  }
  if (value.contains('止盈')) {
    return const Color(0xFFEF6C00);
  }
  if (value.contains('持有')) {
    return const Color(0xFF1565C0);
  }
  if (value.contains('观望')) {
    return const Color(0xFF6D4C41);
  }
  return const Color(0xFF616161);
}

// ---------------------------------------------------------------------------
// Sub-widgets
// ---------------------------------------------------------------------------

class _HeaderCard extends StatelessWidget {
  const _HeaderCard({
    required this.modelLabel,
    required this.isGenerating,
    required this.progressMessage,
    required this.onGenerate,
  });

  final String modelLabel;
  final bool isGenerating;
  final String? progressMessage;
  final VoidCallback? onGenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final primary = theme.colorScheme.primary;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.smart_toy_outlined, color: primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '当前激活模型',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: neutral,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        modelLabel,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey<String>('generate-diagnosis-button'),
                onPressed: onGenerate,
                icon: isGenerating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(isGenerating ? '诊断生成中…' : '立即生成今日诊断'),
              ),
            ),
            if (isGenerating) ...<Widget>[
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      progressMessage ?? '正在生成诊断…',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: neutral,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RiskCard extends StatelessWidget {
  const _RiskCard({required this.report});

  final DiagnosisReport report;

  static final DateFormat _timeFormat = DateFormat('yyyy-MM-dd HH:mm');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final riskColor = _riskColor(report.riskLevel);
    final foreground = _riskForeground(report.riskLevel);
    final hasScore = report.riskScore >= 0;
    final double scoreValue = hasScore
        ? report.riskScore.clamp(0, 100) / 100
        : 0.0;
    final summary = report.portfolioSummary.trim();
    final modelUsed = report.modelUsed.trim();

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: riskColor,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '风险等级：${report.riskLevel}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '生成时间：${_timeFormat.format(report.generatedAt)}',
                    textAlign: TextAlign.right,
                    style: theme.textTheme.bodySmall?.copyWith(color: neutral),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  hasScore ? '${report.riskScore}' : '--',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: riskColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    hasScore ? '/ 100 风险分' : '风险分暂缺',
                    style: theme.textTheme.bodySmall?.copyWith(color: neutral),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: scoreValue,
                minHeight: 10,
                backgroundColor: riskColor.withValues(alpha: 0.15),
                color: riskColor,
              ),
            ),
            if (modelUsed.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '诊断模型：$modelUsed',
                style: theme.textTheme.bodySmall?.copyWith(color: neutral),
              ),
            ],
            if (summary.isNotEmpty) ...<Widget>[
              const Divider(height: 24),
              Text(
                '组合风险评估',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                summary,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NewsCard extends StatelessWidget {
  const _NewsCard({required this.newsImpacts});

  final List<String> newsImpacts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final items = newsImpacts
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList();

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _CardTitle(icon: Icons.newspaper_outlined, title: '今日关联快讯解读'),
            const SizedBox(height: 12),
            if (items.isEmpty)
              Text(
                '暂无相关快讯解读',
                style: theme.textTheme.bodyMedium?.copyWith(color: neutral),
              )
            else
              for (var index = 0; index < items.length; index++)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: index == items.length - 1 ? 0 : 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Icon(
                          Icons.circle,
                          size: 6,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          items[index],
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.45,
                          ),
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

class _HoldingAdvicesSection extends StatelessWidget {
  const _HoldingAdvicesSection({required this.advices});

  final List<HoldingAdvice> advices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '持仓操作建议',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '共 ${advices.length} 只',
                style: theme.textTheme.bodySmall?.copyWith(color: neutral),
              ),
            ],
          ),
        ),
        if (advices.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '暂无个股操作建议',
                style: theme.textTheme.bodyMedium?.copyWith(color: neutral),
              ),
            ),
          )
        else
          for (var index = 0; index < advices.length; index++)
            _AdviceCard(
              key: ValueKey<String>('holding-advice-$index'),
              advice: advices[index],
            ),
      ],
    );
  }
}

class _AdviceCard extends StatelessWidget {
  const _AdviceCard({super.key, required this.advice});

  final HoldingAdvice advice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final symbol = advice.symbol.trim();
    final name = advice.name.trim().isNotEmpty
        ? advice.name.trim()
        : (symbol.isNotEmpty ? symbol : '未知持仓');
    final action = advice.action.trim();
    final actionLabel = action.isEmpty ? '暂无建议' : action;
    final actionColor = _adviceColor(action);
    final reason = advice.reason.trim();

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        name,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (symbol.isNotEmpty && symbol != name) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          symbol,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: neutral,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: actionColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: actionColor.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    actionLabel,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: actionColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              reason.isEmpty ? '暂无详细说明' : reason,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyReportCard extends StatelessWidget {
  const _EmptyReportCard({required this.isGenerating});

  final bool isGenerating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final neutral = theme.colorScheme.onSurfaceVariant;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
        child: Column(
          children: <Widget>[
            Icon(
              Icons.psychology_outlined,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              isGenerating ? '正在生成诊断…' : '暂无诊断记录',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              isGenerating
                  ? '请稍候，正在结合持仓、行情、K 线与快讯进行分析。'
                  : '点击上方“立即生成今日诊断”，获取组合风险等级与操作建议。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: neutral),
            ),
          ],
        ),
      ),
    );
  }
}

class _CardTitle extends StatelessWidget {
  const _CardTitle({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: <Widget>[
        Icon(icon, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _MessageBanner extends StatelessWidget {
  const _MessageBanner({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final background = isError
        ? colorScheme.errorContainer
        : colorScheme.secondaryContainer;
    final foreground = isError
        ? colorScheme.onErrorContainer
        : colorScheme.onSecondaryContainer;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 20,
            color: foreground,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: foreground, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

class _CenteredError extends StatelessWidget {
  const _CenteredError({required this.message, required this.onRetry});

  final String message;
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
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
