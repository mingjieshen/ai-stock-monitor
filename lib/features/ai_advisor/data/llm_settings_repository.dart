import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/constants/llm_presets.dart';
import '../domain/llm_provider_config.dart';

/// Complete snapshot of LLM settings used by the config import/export flow.
class LlmSettingsExport {
  const LlmSettingsExport({
    required this.activeProvider,
    required this.customBaseUrl,
    required this.customModelName,
    required this.apiKeys,
  });

  final LlmProviderId activeProvider;
  final String customBaseUrl;
  final String customModelName;

  /// API keys keyed by provider id name, e.g. `{'deepseek': 'sk-...'}`.
  final Map<String, String> apiKeys;
}

/// Persists BYOK LLM settings (active provider, API keys, custom endpoint).
///
/// Built on `flutter_secure_storage` 11.x, where platform options are passed
/// via the `aOptions` / `iOptions` / ... constructor arguments of
/// [FlutterSecureStorage] and values are read/written with named `key` /
/// `value` parameters.
///
/// Every platform channel call is guarded: in tests or unsupported desktop
/// environments where the plugin channel is missing, reads fall back to safe
/// defaults and writes are silently ignored instead of crashing.
class LlmSettingsRepository {
  LlmSettingsRepository({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String activeProviderKey = 'llm_active_provider';
  static const String customBaseUrlKey = 'llm_custom_base_url';
  static const String customModelNameKey = 'llm_custom_model_name';

  /// Storage key holding the API key for [id], e.g. `llm_api_key_deepseek`.
  static String apiKeyStorageKey(LlmProviderId id) => 'llm_api_key_${id.name}';

  final FlutterSecureStorage _storage;

  /// Returns the active provider, defaulting to DeepSeek when unset or
  /// unreadable.
  Future<LlmProviderId> getActiveProviderId() async {
    final raw = await _read(activeProviderKey);
    if (raw == null) {
      return LlmProviderId.deepseek;
    }
    final normalized = raw.trim().toLowerCase();
    for (final id in LlmProviderId.values) {
      if (id.name == normalized) {
        return id;
      }
    }
    return LlmProviderId.deepseek;
  }

  /// Persists the active provider identifier.
  Future<void> setActiveProviderId(LlmProviderId id) {
    return _write(activeProviderKey, id.name);
  }

  /// Returns the stored API key for [id], or `null` when missing/empty.
  Future<String?> getApiKey(LlmProviderId id) async {
    final raw = await _read(apiKeyStorageKey(id));
    if (raw == null) {
      return null;
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Stores the API key for [id]. An empty/blank key removes the stored value.
  Future<void> setApiKey(LlmProviderId id, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      await _delete(apiKeyStorageKey(id));
      return;
    }
    await _write(apiKeyStorageKey(id), trimmed);
  }

  /// Returns the user-defined base URL for the custom provider (or `''`).
  Future<String> getCustomBaseUrl() async {
    final raw = await _read(customBaseUrlKey);
    return raw?.trim() ?? '';
  }

  /// Persists the user-defined base URL for the custom provider.
  Future<void> setCustomBaseUrl(String baseUrl) {
    return _write(customBaseUrlKey, baseUrl.trim());
  }

  /// Returns the user-defined model name for the custom provider (or `''`).
  Future<String> getCustomModelName() async {
    final raw = await _read(customModelNameKey);
    return raw?.trim() ?? '';
  }

  /// Persists the user-defined model name for the custom provider.
  Future<void> setCustomModelName(String modelName) {
    return _write(customModelNameKey, modelName.trim());
  }

  /// Resolves the complete configuration for the active provider.
  ///
  /// Built-in providers use their preset untouched; the custom provider merges
  /// the user's saved base URL and model name, and exposes the custom model as
  /// its available model option.
  Future<LlmProviderConfig> getActiveProviderConfig() async {
    final activeId = await getActiveProviderId();
    final preset = llmPresetById(activeId);
    if (activeId != LlmProviderId.custom) {
      return preset;
    }
    final baseUrl = await getCustomBaseUrl();
    final modelName = await getCustomModelName();
    return preset.copyWith(
      baseUrl: baseUrl,
      modelName: modelName,
      availableModels: modelName.isEmpty
          ? const <String>[]
          : <String>[modelName],
    );
  }

  /// Collects every stored LLM setting into a single export snapshot.
  Future<LlmSettingsExport> exportSettings() async {
    final apiKeys = <String, String>{};
    for (final id in LlmProviderId.values) {
      final key = await getApiKey(id);
      if (key != null && key.isNotEmpty) {
        apiKeys[id.name] = key;
      }
    }
    return LlmSettingsExport(
      activeProvider: await getActiveProviderId(),
      customBaseUrl: await getCustomBaseUrl(),
      customModelName: await getCustomModelName(),
      apiKeys: apiKeys,
    );
  }

  /// Applies every field of [export] to the local storage.
  Future<void> applyExport(LlmSettingsExport export) async {
    for (final entry in export.apiKeys.entries) {
      LlmProviderId? providerId;
      for (final id in LlmProviderId.values) {
        if (id.name == entry.key.trim().toLowerCase()) {
          providerId = id;
          break;
        }
      }
      if (providerId == null) {
        continue;
      }
      await setApiKey(providerId, entry.value);
    }
    await setCustomBaseUrl(export.customBaseUrl);
    await setCustomModelName(export.customModelName);
    await setActiveProviderId(export.activeProvider);
  }

  Future<String?> _read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {
      // Platform channel unavailable or storage failure; ignore.
    }
  }

  Future<void> _delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {
      // Storage failure; ignore.
    }
  }
}
