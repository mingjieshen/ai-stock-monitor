import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai_advisor/data/llm_settings_repository.dart';
import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show llmSettingsRepositoryProvider;
import '../../portfolio/presentation/portfolio_screen.dart'
    show appDatabaseProvider;
import '../data/analysis_framework.dart';
import '../data/builtin_skills.dart';
import '../data/skill_market_client.dart';
import '../data/skill_repository.dart';
import '../data/skill_review_service.dart';
import '../domain/analysis_skill.dart';
import 'markdown_view.dart';

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

final skillRepositoryProvider = Provider<SkillRepository>((ref) {
  return SkillRepository(ref.watch(appDatabaseProvider));
});

final skillMarketClientProvider = Provider<SkillMarketClient>((ref) {
  return SkillMarketClient();
});

/// Installed skills; built-in skills are seeded on first load.
class InstalledSkillsNotifier extends AsyncNotifier<List<AnalysisSkill>> {
  @override
  Future<List<AnalysisSkill>> build() async {
    final repository = ref.watch(skillRepositoryProvider);
    await _seedBuiltins(repository);
    return repository.getAllSkills();
  }

  Future<void> _seedBuiltins(SkillRepository repository) async {
    for (final skill in builtinSkills) {
      final existing = await repository.getSkillById(skill.id);
      if (existing == null) {
        await repository.upsertSkill(skill);
      }
    }
  }

  Future<void> install(AnalysisSkill skill) async {
    final repository = ref.read(skillRepositoryProvider);
    await repository.upsertSkill(skill);
    state = await AsyncValue.guard(() async {
      await _seedBuiltins(repository);
      return repository.getAllSkills();
    });
  }

  Future<void> remove(String id) async {
    final repository = ref.read(skillRepositoryProvider);
    final activeId = await repository.getActiveSkillId();
    if (activeId == id) {
      await repository.setActiveSkillId('');
      ref.invalidate(activeSkillIdProvider);
    }
    await repository.deleteSkill(id);
    state = await AsyncValue.guard(repository.getAllSkills);
  }
}

final installedSkillsProvider =
    AsyncNotifierProvider<InstalledSkillsNotifier, List<AnalysisSkill>>(
      InstalledSkillsNotifier.new,
    );

/// Active skill id ('' = none).
class ActiveSkillIdNotifier extends Notifier<String> {
  @override
  String build() {
    return '';
  }

  Future<void> load() async {
    final repository = ref.read(skillRepositoryProvider);
    state = await repository.getActiveSkillId();
  }

  Future<void> toggle(String id) async {
    final repository = ref.read(skillRepositoryProvider);
    final next = state == id ? '' : id;
    await repository.setActiveSkillId(next);
    state = next;
  }
}

final activeSkillIdProvider = NotifierProvider<ActiveSkillIdNotifier, String>(
  ActiveSkillIdNotifier.new,
);

/// Effective analysis framework: the user override or the built-in default.
class FrameworkNotifier extends AsyncNotifier<String> {
  @override
  Future<String> build() async {
    final repository = ref.watch(skillRepositoryProvider);
    final override = await repository.getFrameworkOverride();
    return override.isEmpty ? defaultAnalysisFramework : override;
  }

  Future<void> reset() async {
    final repository = ref.read(skillRepositoryProvider);
    await repository.setFrameworkOverride('');
    state = await AsyncValue.guard(() async => defaultAnalysisFramework);
  }

  /// Lets the LLM merge the default framework with every installed skill
  /// into an optimized analysis framework, persisted as the override.
  Future<bool> optimize() async {
    final repository = ref.read(skillRepositoryProvider);
    final settings = ref.read(llmSettingsRepositoryProvider);
    final provider = await settings.getActiveProviderConfig();
    final apiKey = await settings.getApiKey(provider.id);
    if (apiKey == null || apiKey.isEmpty) {
      return false;
    }
    final skills = await repository.getAllSkills();
    final client = OpenAiCompatibleClient();
    final result = await client.chatCompletion(
      provider: provider,
      apiKey: apiKey,
      systemPrompt:
          '你是一名资深的提示词工程与投资分析方法论专家。你的任务是把默认分析'
          '框架与多个分析技能的方法论融合成一份高质量的中文 AI 分析框架,'
          '保持严谨、客观、禁止编造数据的要求。',
      userPrompt: buildOptimizeFrameworkPrompt(
        defaultFramework: defaultAnalysisFramework,
        skills: skills,
      ),
      temperature: 0.5,
    );
    final merged = result.content;
    if (merged == null || merged.trim().isEmpty) {
      return false;
    }
    final cleaned = _cleanFrameworkOutput(merged);
    if (cleaned.isEmpty) {
      return false;
    }
    await repository.setFrameworkOverride(cleaned);
    state = await AsyncValue.guard(() async => cleaned);
    return true;
  }
}

final frameworkProvider = AsyncNotifierProvider<FrameworkNotifier, String>(
  FrameworkNotifier.new,
);

/// Builds the framework-optimization prompt. Pure and deterministic.
String buildOptimizeFrameworkPrompt({
  required String defaultFramework,
  required List<AnalysisSkill> skills,
}) {
  final buffer = StringBuffer();
  buffer.writeln('请把下面的「默认分析框架」与「技能方法论」融合,'
      '输出一份优化后的中文分析框架。');
  buffer.writeln();
  buffer.writeln('要求:');
  buffer.writeln(
    '1. 保留默认框架中「严格输出 JSON、不编造数据、客观严谨」的硬性约束;',
  );
  buffer.writeln(
    '2. 从各技能中提炼可执行的分析步骤、评分口径与输出要素,去重并组织成'
    '清晰的章节结构(如:分析步骤/指标体系/评分标准/输出要素/风险控制);',
  );
  buffer.writeln('3. 只输出优化后的框架正文(中文),不要任何解释性文字、'
      '不要代码块标记。');
  buffer.writeln();
  buffer.writeln('【默认分析框架】');
  buffer.writeln(defaultFramework);
  buffer.writeln();
  buffer.writeln('【技能方法论】');
  for (var i = 0; i < skills.length; i++) {
    buffer.writeln('--- 技能 ${i + 1}:${skills[i].name} ---');
    buffer.writeln(skills[i].content);
  }
  return buffer.toString();
}

String _cleanFrameworkOutput(String raw) {
  var text = raw.trim();
  final fence = RegExp(r'^```[a-zA-Z]*\s*([\s\S]*?)```$');
  final match = fence.firstMatch(text);
  if (match != null) {
    text = match.group(1)!.trim();
  }
  return text;
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// 「技能」tab: search GitHub for stock-analysis skills, install them,
/// activate one as the methodology applied to AI analysis, and let the LLM
/// merge all skills into an optimized analysis framework.
class SkillMarketScreen extends ConsumerStatefulWidget {
  const SkillMarketScreen({super.key});

  @override
  ConsumerState<SkillMarketScreen> createState() => _SkillMarketScreenState();
}

class _SkillMarketScreenState extends ConsumerState<SkillMarketScreen> {
  static const List<String> _presetQueries = <String>[
    'claude skill 股票',
    'claude skill stock analysis',
    'claude skill 价值投资',
    'A股 量化 skill',
    'trading skill 技术分析',
  ];

  final TextEditingController _searchController = TextEditingController();

  List<SkillSearchResult> _searchResults = const <SkillSearchResult>[];
  bool _searching = false;
  String? _searchError;
  bool _searched = false;

  bool _optimizing = false;

  @override
  void initState() {
    super.initState();
    // Load the persisted active skill id once the tab is opened.
    Future<void>.microtask(
      () => ref.read(activeSkillIdProvider.notifier).load(),
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || _searching) {
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
      _searched = true;
    });
    final results = await ref
        .read(skillMarketClientProvider)
        .searchSkills(trimmed);
    if (!mounted) {
      return;
    }
    setState(() {
      _searching = false;
      _searchResults = results;
      if (results.isEmpty) {
        _searchError = '未找到相关仓库(也可能触发了 GitHub 未登录搜索频率限制,'
            '请稍后再试)';
      }
    });
  }

  Future<void> _openSkillDetail(
    SkillSearchResult result,
  ) async {
    final client = ref.read(skillMarketClientProvider);
    final files = await client.listSkillFiles(
      result.fullName,
      branch: result.defaultBranch,
    );
    final firstFile = files.isEmpty ? null : files.first;
    if (!mounted) {
      return;
    }
    final content = firstFile == null
        ? null
        : await client.fetchRawContent(
            result.fullName,
            branch: result.defaultBranch,
            path: firstFile.path,
          );
    if (!mounted) {
      return;
    }
    await _showSkillPreview(
      title: result.fullName,
      subtitle: '${result.description}\n'
          '⭐ ${result.stars} · ${result.htmlUrl}',
      content: content ?? '(该仓库未找到 SKILL.md / README.md 文件)',
    );
    if (content != null && firstFile != null && mounted) {
      // Pre-install safety review: the LLM (or the built-in local rule check
      // when no API key is configured) judges the risk and whether the skill
      // can work inside this app; the user decides based on the verdict.
      final review = await _SkillReviewDialog.show(
        context,
        name: result.repoName,
        description: result.description,
        content: content,
        settingsRepository: ref.read(llmSettingsRepositoryProvider),
      );
      if (review != null && mounted) {
        await ref.read(installedSkillsProvider.notifier).install(
              AnalysisSkill(
                id: 'github-${result.fullName}',
                name: result.repoName,
                source: AnalysisSkillSource.github,
                author: result.owner,
                description: result.description,
                content: content,
                originUrl: result.htmlUrl,
                createdAt: DateTime.now(),
                riskLevel: review.riskLevel,
                reviewSummary: review.riskSummary,
              ),
            );
        if (mounted) {
          _showSnack(
            '已安装技能「${result.repoName}」'
            '(安全审查:${review.riskLevel}风险${review.supported ? '' : ',部分诉求不支持'})',
          );
        }
      }
    }
  }

  Future<void> _showSkillPreview({
    required String title,
    required String subtitle,
    required String content,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: double.maxFinite,
          height: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                subtitle,
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Expanded(
                child: MarkdownView(markdown: content),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _optimizeFramework() async {
    if (_optimizing) {
      return;
    }
    setState(() => _optimizing = true);
    final success = await ref.read(frameworkProvider.notifier).optimize();
    if (!mounted) {
      return;
    }
    setState(() => _optimizing = false);
    _showSnack(
      success
          ? '分析框架已优化并启用'
          : '优化失败:请先在「设置」页配置当前大模型的 API Key',
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skillsAsync = ref.watch(installedSkillsProvider);
    final activeSkillId = ref.watch(activeSkillIdProvider);
    final frameworkAsync = ref.watch(frameworkProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('分析技能')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: <Widget>[
          _sectionTitle(theme, '已安装技能'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '启用的技能会作为方法论注入 AI 诊断与个股深度分析;'
              '未启用仅保留参考。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 6),
          skillsAsync.when(
            data: (skills) => Column(
              children: <Widget>[
                for (final skill in skills)
                  _InstalledSkillTile(
                    skill: skill,
                    active: activeSkillId == skill.id,
                    onToggle: () async {
                      await ref
                          .read(activeSkillIdProvider.notifier)
                          .toggle(skill.id);
                    },
                    onView: () => _showSkillPreview(
                      title: skill.name,
                      subtitle:
                          '${skill.description ?? ''}\n${skill.originUrl ?? ''}',
                      content: skill.content,
                    ),
                    onDelete: skill.source == AnalysisSkillSource.builtin
                        ? null
                        : () => ref
                            .read(installedSkillsProvider.notifier)
                            .remove(skill.id),
                  ),
              ],
            ),
            loading: () => const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => Padding(
              padding: const EdgeInsets.all(16),
              child: Text('加载失败:$error'),
            ),
          ),
          const Divider(height: 28),
          _sectionTitle(theme, '在线技能市场'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '搜索 GitHub 上的股票分析 Agent 技能(基于 GitHub 公开搜索接口,'
              '未登录有频率限制),查看后一键安装到本机。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    decoration: const InputDecoration(
                      hintText: '输入搜索词,如:claude skill 股票',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    textInputAction: TextInputAction.search,
                    onSubmitted: _search,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _searching
                      ? null
                      : () => _search(_searchController.text),
                  child: _searching
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('搜索'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final query in _presetQueries)
                  ActionChip(
                    label: Text(query),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      _searchController.text = query;
                      _search(query);
                    },
                  ),
              ],
            ),
          ),
          if (_searchError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Text(
                _searchError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          if (_searched && _searchError == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Text(
                '找到 ${_searchResults.length} 个仓库',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          for (final result in _searchResults)
            _SearchResultTile(
              result: result,
              onOpen: () => _openSkillDetail(result),
            ),
          const Divider(height: 28),
          _sectionTitle(theme, 'AI 分析框架'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '一键让大模型融合所有已安装技能的方法论,生成优化后的分析框架,'
              '替代默认框架用于所有 AI 分析。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Row(
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _optimizing ? null : _optimizeFramework,
                  icon: _optimizing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_fix_high),
                  label: Text(_optimizing ? '融合优化中…' : '用已安装技能优化分析框架'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () async {
                    await ref.read(frameworkProvider.notifier).reset();
                    if (mounted) {
                      _showSnack('已恢复默认分析框架');
                    }
                  },
                  child: const Text('恢复默认'),
                ),
              ],
            ),
          ),
          frameworkAsync.when(
            data: (framework) {
              final isDefault = framework == defaultAnalysisFramework;
              return ExpansionTile(
                title: Text(
                  isDefault ? '当前使用:默认分析框架' : '当前使用:优化后的分析框架',
                ),
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: MarkdownView(
                      markdown: framework,
                      scrollable: false,
                    ),
                  ),
                ],
              );
            },
            loading: () => const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => Padding(
              padding: const EdgeInsets.all(16),
              child: Text('加载失败:$error'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Text(
        title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Pre-install safety review dialog.
///
/// Runs the LLM review when an API key is configured (falling back to the
/// deterministic local rule check otherwise), shows the verdict — risk level,
/// supportability, concrete issues and a recommendation — and only installs
/// after the user confirms. Returns `null` when cancelled.
class _SkillReviewDialog extends StatefulWidget {
  const _SkillReviewDialog({
    required this.name,
    required this.description,
    required this.content,
    required this.settingsRepository,
  });

  final String name;
  final String description;
  final String content;
  final LlmSettingsRepository settingsRepository;

  static Future<SkillReviewResult?> show(
    BuildContext context, {
    required String name,
    required String description,
    required String content,
    required LlmSettingsRepository settingsRepository,
  }) {
    return showDialog<SkillReviewResult>(
      context: context,
      builder: (_) => _SkillReviewDialog(
        name: name,
        description: description,
        content: content,
        settingsRepository: settingsRepository,
      ),
    );
  }

  @override
  State<_SkillReviewDialog> createState() => _SkillReviewDialogState();
}

class _SkillReviewDialogState extends State<_SkillReviewDialog> {
  SkillReviewResult? _result;
  bool _reviewing = true;

  @override
  void initState() {
    super.initState();
    _runReview();
  }

  Future<void> _runReview() async {
    SkillReviewResult? reviewed;
    try {
      final settings = widget.settingsRepository;
      final provider = await settings.getActiveProviderConfig();
      final apiKey = await settings.getApiKey(provider.id);
      if (apiKey != null && apiKey.trim().isNotEmpty) {
        reviewed = await SkillReviewService().reviewWithAi(
          provider: provider,
          apiKey: apiKey.trim(),
          name: widget.name,
          description: widget.description,
          content: widget.content,
        );
      }
    } catch (_) {
      reviewed = null;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _result = reviewed ??
          SkillReviewService.localReview(
            name: widget.name,
            description: widget.description,
            content: widget.content,
          );
      _reviewing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    return AlertDialog(
      title: const Text('安装前安全审查'),
      scrollable: true,
      content: _reviewing
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const CircularProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(
                    'AI 正在审查技能内容(风险、注入、是否支持)…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    _riskBadge(theme, result!.riskLevel),
                    const SizedBox(width: 8),
                    if (result.supported)
                      _reviewBadge(
                        theme,
                        '支持:可在本应用中使用',
                        const Color(0xFF43A047),
                      )
                    else
                      _reviewBadge(
                        theme,
                        '部分诉求本应用不支持',
                        const Color(0xFFE53935),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (result.riskSummary.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(result.riskSummary, style: theme.textTheme.bodyMedium),
                  ),
                if (result.issues.isNotEmpty) ...<Widget>[
                  Text(
                    '审查发现(${result.issues.length}):',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final issue in result.issues)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text('• ', style: theme.textTheme.bodySmall),
                          Expanded(
                            child: Text(issue, style: theme.textTheme.bodySmall),
                          ),
                        ],
                      ),
                    ),
                ],
                if (result.recommendation.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '建议:${result.recommendation}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  '(${result.sourceLabel} · 技能内容只是提示词文本,'
                  '本应用不会执行其中任何代码)',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        if (!_reviewing)
          FilledButton(
            style: result == null || result.supported
                ? null
                : FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    foregroundColor: theme.colorScheme.onError,
                  ),
            onPressed: () => Navigator.of(context).pop(result),
            child: Text(
              result == null || result.supported ? '确认安装' : '仍要安装',
            ),
          ),
      ],
    );
  }

  Widget _riskBadge(ThemeData theme, String level) {
    final color = _skillRiskColor(level);
    return _reviewBadge(theme, '风险等级:$level', color);
  }

  Widget _reviewBadge(ThemeData theme, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Color for a risk level (低=green / 中=amber / 高=red; default grey).
Color _skillRiskColor(String level) {
  switch (level) {
    case '低':
      return const Color(0xFF43A047);
    case '中':
      return const Color(0xFFFB8C00);
    case '高':
      return const Color(0xFFE53935);
    default:
      return const Color(0xFF757575);
  }
}

class _InstalledSkillTile extends StatelessWidget {
  const _InstalledSkillTile({
    required this.skill,
    required this.active,
    required this.onToggle,
    required this.onView,
    this.onDelete,
  });

  final AnalysisSkill skill;
  final bool active;
  final VoidCallback onToggle;
  final VoidCallback onView;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sourceLabel = switch (skill.source) {
      AnalysisSkillSource.builtin => '内置',
      AnalysisSkillSource.github => 'GitHub',
      AnalysisSkillSource.custom => '自定义',
    };
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: Icon(
          active ? Icons.check_circle : Icons.radio_button_unchecked,
          color: active
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
        ),
        title: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                skill.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            if (skill.riskLevel != null && skill.riskLevel!.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(left: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: _skillRiskColor(skill.riskLevel!)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${skill.riskLevel}风险',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: _skillRiskColor(skill.riskLevel!),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        subtitle: Text(
          '${skill.description ?? ''}\n'
          '来源:$sourceLabel${skill.author == null ? '' : ' · ${skill.author}'}'
          '${skill.reviewSummary == null ? '' : '\n审查:${skill.reviewSummary}'}',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
        isThreeLine: true,
        onTap: onToggle,
        trailing: PopupMenuButton<String>(
          onSelected: (value) {
            if (value == 'view') {
              onView();
            } else if (value == 'delete' && onDelete != null) {
              onDelete!();
            }
          },
          itemBuilder: (_) => <PopupMenuEntry<String>>[
            const PopupMenuItem<String>(
              value: 'view',
              child: Text('查看内容'),
            ),
            if (onDelete != null)
              const PopupMenuItem<String>(
                value: 'delete',
                child: Text('删除'),
              ),
          ],
        ),
      ),
    );
  }
}

class _SearchResultTile extends StatelessWidget {
  const _SearchResultTile({required this.result, required this.onOpen});

  final SkillSearchResult result;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        title: Text(
          result.fullName,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          '⭐ ${result.stars}'
          '${result.description.isEmpty ? '' : '\n${result.description}'}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: FilledButton.tonal(
          onPressed: onOpen,
          child: const Text('查看/安装'),
        ),
      ),
    );
  }
}
