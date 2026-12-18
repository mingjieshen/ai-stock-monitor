import '../../features/ai_advisor/domain/llm_provider_config.dart';

/// Built-in OpenAI-compatible provider presets.
///
/// API keys are not stored here; users bring their own keys through
/// `LlmSettingsRepository`.
const List<LlmProviderConfig> llmPresets = <LlmProviderConfig>[
  LlmProviderConfig(
    id: LlmProviderId.deepseek,
    displayName: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    modelName: 'deepseek-chat',
    availableModels: <String>['deepseek-chat', 'deepseek-reasoner'],
  ),
  LlmProviderConfig(
    id: LlmProviderId.qwen,
    displayName: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    modelName: 'qwen-plus',
    availableModels: <String>['qwen-plus', 'qwen-max'],
  ),
  LlmProviderConfig(
    id: LlmProviderId.kimi,
    displayName: 'Kimi',
    baseUrl: 'https://api.moonshot.cn/v1',
    modelName: 'moonshot-v1-8k',
    availableModels: <String>['moonshot-v1-8k', 'moonshot-v1-32k'],
  ),
  LlmProviderConfig(
    id: LlmProviderId.openai,
    displayName: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    modelName: 'gpt-4o-mini',
    availableModels: <String>['gpt-4o-mini', 'gpt-4o'],
  ),
  LlmProviderConfig(
    id: LlmProviderId.custom,
    displayName: '自定义',
    baseUrl: '',
    modelName: '',
    availableModels: <String>[],
  ),
];

/// Looks up the preset for [id], falling back to DeepSeek if not found.
LlmProviderConfig llmPresetById(LlmProviderId id) {
  for (final preset in llmPresets) {
    if (preset.id == id) {
      return preset;
    }
  }
  return llmPresets.first;
}
