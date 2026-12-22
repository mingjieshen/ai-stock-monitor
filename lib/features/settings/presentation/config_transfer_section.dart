import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai_advisor/presentation/collapsible_section.dart';
import '../../ai_advisor/presentation/settings_screen.dart'
    show
        activeLlmProviderProvider,
        llmSettingsRepositoryProvider,
        llmSettingsRevisionProvider;
import '../../monitor/presentation/monitor_config_provider.dart'
    show monitorConfigProvider, monitorConfigRepositoryProvider;
import '../../portfolio/domain/holding.dart';
import '../../portfolio/presentation/portfolio_screen.dart'
    show holdingsProvider, portfolioRepositoryProvider;
import '../../skills/presentation/skill_market_screen.dart'
    show
        activeSkillIdProvider,
        frameworkProvider,
        installedSkillsProvider,
        skillRepositoryProvider;
import '../data/config_transfer.dart';

/// 「配置迁移」section: two independent import/export blocks.
///
/// 1. 监控与AI配置 — monitor thresholds + LLM provider settings (API keys
///    always included) + installed skills + framework.
/// 2. 持仓数据 — the holdings list; export supports selecting a subset.
class ConfigTransferSection extends ConsumerWidget {
  const ConfigTransferSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return CollapsibleSection(
      key: const ValueKey<String>('section-transfer'),
      icon: Icons.swap_horiz,
      title: '配置迁移',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
        Card(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.tune, size: 20, color: theme.colorScheme.primary),
                    const SizedBox(width: 6),
                    Text(
                      '监控与AI配置',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '监测周期、波动阈值、止盈止损、大模型提供商与 API Key、'
                  '已安装的分析技能与框架。复制后粘贴到任何文本即可分享或备份,'
                  '导入会覆盖本地同名配置。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.tonalIcon(
                      onPressed: () => _copyAppConfig(context, ref),
                      icon: const Icon(Icons.copy),
                      label: const Text('复制配置'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _importAppConfig(context, ref),
                      icon: const Icon(Icons.paste),
                      label: const Text('导入配置'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Card(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.pie_chart_outline,
                      size: 20,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '持仓数据',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '持仓列表(股票代码、名称、数量、成本价)。导出时可以选择'
                  '单只或全部;导入为合并模式(同名股票覆盖)。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.tonalIcon(
                      onPressed: () => _copyHoldings(context, ref),
                      icon: const Icon(Icons.copy),
                      label: const Text('复制持仓'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _importHoldings(context, ref),
                      icon: const Icon(Icons.paste),
                      label: const Text('导入持仓'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Card(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.archive_outlined,
                      size: 20,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '全部配置(一键备份)',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '一份 JSON 同时包含监控与AI配置(含 API Key)、分析技能与全部'
                  '持仓,适合换机迁移或完整备份。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.tonalIcon(
                      onPressed: () => _copyFullBackup(context, ref),
                      icon: const Icon(Icons.copy),
                      label: const Text('复制全部'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _importFullBackup(context, ref),
                      icon: const Icon(Icons.paste),
                      label: const Text('导入全部'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 监控与AI配置
  // -------------------------------------------------------------------------

  Future<void> _copyAppConfig(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final monitorRepository = ref.read(monitorConfigRepositoryProvider);
    final llmRepository = ref.read(llmSettingsRepositoryProvider);
    final skillRepository = ref.read(skillRepositoryProvider);
    final monitor = await monitorRepository.loadConfig();
    final ai = await llmRepository.exportSettings();
    final skills = await skillRepository.getAllSkills();
    final activeSkillId = await skillRepository.getActiveSkillId();
    final frameworkOverride = await skillRepository.getFrameworkOverride();
    final json = ConfigTransfer.buildAppConfigJson(
      monitor: monitor,
      ai: ai,
      skills: skills,
      activeSkillId: activeSkillId,
      frameworkOverride: frameworkOverride,
    );
    await Clipboard.setData(ClipboardData(text: json));
    if (context.mounted) {
      _showSnack(context, '监控与AI配置已复制到剪贴板(含 API Key,请勿外传)');
    }
  }

  Future<void> _importAppConfig(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final text = await _promptImportText(
      context,
      title: '导入监控与AI配置',
      hint: '粘贴「监控与AI配置」的 JSON 内容',
    );
    if (text == null || !context.mounted) {
      return;
    }
    final AppConfigImport imported;
    try {
      imported = ConfigTransfer.parseAppConfigJson(text);
    } on ConfigParseException catch (error) {
      _showSnack(context, error.message);
      return;
    }
    final summary = await _applyAppConfigImport(ref, imported);
    if (context.mounted) {
      _showSnack(context, summary);
    }
  }

  /// Applies an imported app-config block (monitor + AI + skills + framework)
  /// and returns a human-readable summary of what was imported.
  Future<String> _applyAppConfigImport(
    WidgetRef ref,
    AppConfigImport imported,
  ) async {
    final monitorRepository = ref.read(monitorConfigRepositoryProvider);
    final llmRepository = ref.read(llmSettingsRepositoryProvider);
    final skillRepository = ref.read(skillRepositoryProvider);

    await monitorRepository.saveConfig(imported.monitor);
    await llmRepository.applyExport(imported.ai);
    for (final skill in imported.skills) {
      await skillRepository.upsertSkill(skill);
    }
    await skillRepository.setActiveSkillId(imported.activeSkillId);
    await skillRepository.setFrameworkOverride(imported.frameworkOverride);

    ref.invalidate(monitorConfigProvider);
    ref.invalidate(activeLlmProviderProvider);
    ref.invalidate(installedSkillsProvider);
    ref.invalidate(activeSkillIdProvider);
    ref.invalidate(frameworkProvider);
    // Tell the settings screen to reload its local API-key/base-url/model
    // controllers so the imported values show up without an app restart.
    ref.read(llmSettingsRevisionProvider.notifier).bump();

    return '已导入:监控配置、AI 配置(含 API Key)、${imported.skills.length} 个技能';
  }

  Future<void> _copyFullBackup(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final monitorRepository = ref.read(monitorConfigRepositoryProvider);
    final llmRepository = ref.read(llmSettingsRepositoryProvider);
    final skillRepository = ref.read(skillRepositoryProvider);
    final portfolioRepository = ref.read(portfolioRepositoryProvider);
    final monitor = await monitorRepository.loadConfig();
    final ai = await llmRepository.exportSettings();
    final skills = await skillRepository.getAllSkills();
    final activeSkillId = await skillRepository.getActiveSkillId();
    final frameworkOverride = await skillRepository.getFrameworkOverride();
    final holdings = await portfolioRepository.getAllHoldings();
    final json = ConfigTransfer.buildFullBackupJson(
      monitor: monitor,
      ai: ai,
      skills: skills,
      activeSkillId: activeSkillId,
      frameworkOverride: frameworkOverride,
      holdings: holdings,
    );
    await Clipboard.setData(ClipboardData(text: json));
    if (context.mounted) {
      _showSnack(
        context,
        '全部配置已复制到剪贴板(${holdings.length} 只持仓;含 API Key,请勿外传)',
      );
    }
  }

  Future<void> _importFullBackup(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final text = await _promptImportText(
      context,
      title: '导入全部配置',
      hint: '粘贴「全部配置」的备份 JSON 内容',
    );
    if (text == null || !context.mounted) {
      return;
    }
    final FullBackupImport imported;
    try {
      imported = ConfigTransfer.parseFullBackupJson(text);
    } on ConfigParseException catch (error) {
      _showSnack(context, error.message);
      return;
    }
    final appSummary = await _applyAppConfigImport(ref, imported.appConfig);
    final portfolioRepository = ref.read(portfolioRepositoryProvider);
    for (final holding in imported.holdings) {
      await portfolioRepository.upsertHolding(holding);
    }
    ref.invalidate(holdingsProvider);
    if (context.mounted) {
      _showSnack(
        context,
        '$appSummary;已导入 ${imported.holdings.length} 只持仓(合并模式)',
      );
    }
  }

  // -------------------------------------------------------------------------
  // 持仓数据
  // -------------------------------------------------------------------------

  Future<void> _copyHoldings(BuildContext context, WidgetRef ref) async {
    final repository = ref.read(portfolioRepositoryProvider);
    final holdings = await repository.getAllHoldings();
    if (holdings.isEmpty) {
      if (context.mounted) {
        _showSnack(context, '当前没有持仓数据');
      }
      return;
    }
    if (!context.mounted) {
      return;
    }
    final selected = await _selectHoldings(context, holdings);
    if (selected == null || !context.mounted) {
      return;
    }
    final json = ConfigTransfer.buildHoldingsJson(selected);
    await Clipboard.setData(ClipboardData(text: json));
    if (context.mounted) {
      _showSnack(
        context,
        selected.length == holdings.length
            ? '全部持仓已复制到剪贴板(${selected.length} 只)'
            : '已复制所选持仓(${selected.length} 只)',
      );
    }
  }

  Future<void> _importHoldings(BuildContext context, WidgetRef ref) async {
    final text = await _promptImportText(
      context,
      title: '导入持仓数据',
      hint: '粘贴「持仓数据」的 JSON 内容',
    );
    if (text == null || !context.mounted) {
      return;
    }
    final List<Holding> holdings;
    try {
      holdings = ConfigTransfer.parseHoldingsJson(text);
    } on ConfigParseException catch (error) {
      _showSnack(context, error.message);
      return;
    }
    if (holdings.isEmpty) {
      _showSnack(context, 'JSON 中没有有效的持仓记录');
      return;
    }
    final repository = ref.read(portfolioRepositoryProvider);
    for (final holding in holdings) {
      await repository.upsertHolding(holding);
    }
    ref.invalidate(holdingsProvider);
    if (context.mounted) {
      _showSnack(context, '已导入 ${holdings.length} 只持仓(合并模式)');
    }
  }

  Future<List<Holding>?> _selectHoldings(
    BuildContext context,
    List<Holding> holdings,
  ) async {
    if (holdings.length == 1) {
      return holdings;
    }
    final selected = <String>{for (final holding in holdings) holding.fullSymbol};
    final result = await showDialog<List<Holding>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          return AlertDialog(
            title: const Text('选择要导出的持仓'),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  CheckboxListTile(
                    controlAffinity: ListTileControlAffinity.leading,
                    value: selected.length == holdings.length,
                    onChanged: (checked) {
                      setDialogState(() {
                        if (checked == true) {
                          selected.addAll(
                            holdings.map((h) => h.fullSymbol),
                          );
                        } else {
                          selected.clear();
                        }
                      });
                    },
                    title: const Text('全选'),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: <Widget>[
                        for (final holding in holdings)
                          CheckboxListTile(
                            controlAffinity: ListTileControlAffinity.leading,
                            value: selected.contains(holding.fullSymbol),
                            onChanged: (checked) {
                              setDialogState(() {
                                if (checked == true) {
                                  selected.add(holding.fullSymbol);
                                } else {
                                  selected.remove(holding.fullSymbol);
                                }
                              });
                            },
                            title: Text(
                              '${holding.name}(${holding.code})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop(
                    holdings
                        .where((h) => selected.contains(h.fullSymbol))
                        .toList(),
                  );
                },
                child: const Text('复制所选'),
              ),
            ],
          );
        },
      ),
    );
    return result;
  }

  Future<String?> _promptImportText(
    BuildContext context, {
    required String title,
    required String hint,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _ImportTextDialog(title: title, hint: hint),
    );
  }

  void _showSnack(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Dialog for pasting an import JSON document.
///
/// The [TextEditingController] is owned by this widget's state and disposed
/// in [dispose], i.e. only after the dialog route (and its exit animation)
/// has been fully removed. Disposing it earlier — e.g. right after
/// `showDialog` returns in the caller — would throw
/// "A TextEditingController was used after being disposed".
class _ImportTextDialog extends StatefulWidget {
  const _ImportTextDialog({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  State<_ImportTextDialog> createState() => _ImportTextDialogState();
}

class _ImportTextDialogState extends State<_ImportTextDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _inlineError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text ?? '';
    if (text.isNotEmpty) {
      _controller.text = text;
      if (mounted) {
        setState(() => _inlineError = null);
      }
    } else if (mounted) {
      setState(() => _inlineError = '剪贴板为空');
    }
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _inlineError = '请先粘贴 JSON 内容');
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      // The paste field plus the buttons overflow the available height when
      // the keyboard is open (e.g. BOTTOM OVERFLOWED BY 18 PIXELS); a
      // scrollable dialog keeps the actions pinned at the bottom and lets the
      // content scroll instead of overflowing.
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          TextField(
            controller: _controller,
            maxLines: 8,
            minLines: 5,
            decoration: InputDecoration(
              hintText: widget.hint,
              border: const OutlineInputBorder(),
              isDense: true,
              errorText: _inlineError,
            ),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: _pasteFromClipboard,
            icon: const Icon(Icons.content_paste, size: 16),
            label: const Text('从剪贴板粘贴'),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('导入'),
        ),
      ],
    );
  }
}
