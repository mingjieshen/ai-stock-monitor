import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show llmSettingsRepositoryProvider;
import '../domain/market_models.dart';
import 'market_screen.dart' show marketClientProvider;

/// Opens the research-report reading sheet with the full text and an AI
/// summary action.
Future<void> showResearchReportSheet(
  BuildContext context,
  ResearchReport report,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ResearchReportSheet(report: report),
  );
}

class _ResearchReportSheet extends ConsumerStatefulWidget {
  const _ResearchReportSheet({required this.report});

  final ResearchReport report;

  @override
  ConsumerState<_ResearchReportSheet> createState() =>
      _ResearchReportSheetState();
}

class _ResearchReportSheetState extends ConsumerState<_ResearchReportSheet> {
  String? _content;
  bool _loadingContent = false;

  String? _summary;
  bool _summarizing = false;
  String? _summaryError;

  @override
  void initState() {
    super.initState();
    _loadContent();
  }

  Future<void> _loadContent() async {
    if (widget.report.infoCode.isEmpty) {
      setState(() => _loadingContent = false);
      return;
    }
    setState(() => _loadingContent = true);
    final content = await ref
        .read(marketClientProvider)
        .fetchReportContent(widget.report.infoCode);
    if (!mounted) {
      return;
    }
    setState(() {
      _content = content;
      _loadingContent = false;
    });
  }

  Future<void> _summarize() async {
    if (_summarizing) {
      return;
    }
    setState(() {
      _summarizing = true;
      _summaryError = null;
    });
    final settings = ref.read(llmSettingsRepositoryProvider);
    final provider = await settings.getActiveProviderConfig();
    final apiKey = await settings.getApiKey(provider.id);
    if (apiKey == null || apiKey.isEmpty) {
      setState(() {
        _summarizing = false;
        _summaryError = '未配置 API Key,无法生成 AI 摘要(设置页可配置)';
      });
      return;
    }
    final report = widget.report;
    final buffer = StringBuffer();
    buffer.writeln('请用中文对下面的研报做 200 字以内的摘要,'
        '包含:核心观点、主要依据、关键预测(盈利/估值)。');
    buffer.writeln('【研报信息】');
    buffer.writeln('标题:${report.title}');
    buffer.writeln('标的:${report.stockName}(${report.stockCode})');
    buffer.writeln('机构:${report.orgName}');
    buffer.writeln('评级:${report.ratingName}');
    buffer.writeln(
      '预测:今年EPS ${report.thisYearEps},今年PE ${report.thisYearPe}',
    );
    final content = _content;
    if (content != null && content.trim().isNotEmpty) {
      buffer.writeln('【研报正文(节选)】');
      final trimmed = content.trim();
      buffer.writeln(
        trimmed.length > 6000 ? trimmed.substring(0, 6000) : trimmed,
      );
    } else {
      buffer.writeln('(正文未获取到,请仅基于以上信息摘要,并说明信息有限)');
    }

    final result = await OpenAiCompatibleClient().chatCompletion(
      provider: provider,
      apiKey: apiKey.trim(),
      systemPrompt: '你是专业的券商研报解读助手,摘要客观准确、不编造内容。',
      userPrompt: buffer.toString(),
      temperature: 0.4,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _summarizing = false;
      final summary = result.content?.trim() ?? '';
      _summary = summary.isEmpty ? null : summary;
      if (summary.isEmpty) {
        _summaryError = 'AI 摘要生成失败:${result.errorDescription ?? '返回为空'}';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final report = widget.report;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.97,
      builder: (context, scrollController) {
        return ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: <Widget>[
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              report.title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                _metaChip(theme, '${report.stockName}(${report.stockCode})'),
                _metaChip(theme, report.orgName),
                if (report.ratingName.isNotEmpty) _metaChip(theme, report.ratingName),
                if (report.researcher.isNotEmpty)
                  _metaChip(theme, '研究员:${report.researcher}'),
                _metaChip(
                  theme,
                  'EPS ${report.thisYearEps.isEmpty ? '--' : report.thisYearEps} / '
                  'PE ${report.thisYearPe.isEmpty ? '--' : report.thisYearPe}',
                ),
                if (report.publishDate.isNotEmpty)
                  _metaChip(theme, report.publishDate.split(' ').first),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _summarizing ? null : _summarize,
              icon: _summarizing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_awesome, size: 16),
              label: Text(
                _summarizing
                    ? 'AI 摘要生成中…'
                    : (_summary == null ? '生成 AI 摘要' : '重新生成 AI 摘要'),
              ),
            ),
            if (_summaryError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _summaryError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            if (_summary != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.5,
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _summary!,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Text(
              '研报正文',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            if (_loadingContent)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_content == null)
              Text(
                '正文加载失败(正文接口可能不可用),可仅使用 AI 摘要。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              SelectableText(
                _content!,
                style: const TextStyle(fontSize: 13, height: 1.6),
              ),
          ],
        );
      },
    );
  }

  Widget _metaChip(ThemeData theme, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall,
      ),
    );
  }
}
