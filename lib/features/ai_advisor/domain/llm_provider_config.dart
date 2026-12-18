/// Supported LLM providers for BYOK (bring your own key) mode.
enum LlmProviderId { deepseek, qwen, kimi, openai, custom }

/// Static configuration of an OpenAI-compatible LLM provider.
///
/// The API key is intentionally not part of this model; it is stored and
/// managed separately by the settings repository.
class LlmProviderConfig {
  const LlmProviderConfig({
    required this.id,
    required this.displayName,
    required this.baseUrl,
    required this.modelName,
    required this.availableModels,
  });

  /// Provider identifier.
  final LlmProviderId id;

  /// Human-readable provider name shown in the UI.
  final String displayName;

  /// OpenAI-compatible API base URL, e.g. `https://api.deepseek.com/v1`.
  final String baseUrl;

  /// Currently selected model name.
  final String modelName;

  /// Models offered by this provider.
  final List<String> availableModels;

  /// Returns a copy with the given fields replaced.
  LlmProviderConfig copyWith({
    LlmProviderId? id,
    String? displayName,
    String? baseUrl,
    String? modelName,
    List<String>? availableModels,
  }) {
    return LlmProviderConfig(
      id: id ?? this.id,
      displayName: displayName ?? this.displayName,
      baseUrl: baseUrl ?? this.baseUrl,
      modelName: modelName ?? this.modelName,
      availableModels: availableModels ?? this.availableModels,
    );
  }
}
