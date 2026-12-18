import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/llm_presets.dart';
import '../../monitor/data/monitor_config_repository.dart';
import '../../monitor/domain/monitor_config.dart';
import '../../monitor/services/background_monitor_service.dart';
import '../data/llm_settings_repository.dart';
import '../domain/llm_provider_config.dart';

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

/// BYOK LLM settings repository. Override in tests with an in-memory
/// implementation to avoid touching `flutter_secure_storage`.
final llmSettingsRepositoryProvider = Provider<LlmSettingsRepository>((ref) {
  return LlmSettingsRepository();
});

/// Persistence for polling interval and alert thresholds. Override in tests
/// with an in-memory implementation to avoid touching `shared_preferences`.
final monitorConfigRepositoryProvider = Provider<MonitorConfigRepository>((
  ref,
) {
  return MonitorConfigRepository();
});

/// Active LLM provider configuration (preset or custom endpoint).
class ActiveLlmProviderNotifier extends AsyncNotifier<LlmProviderConfig> {
  @override
  Future<LlmProviderConfig> build() {
    return ref.watch(llmSettingsRepositoryProvider).getActiveProviderConfig();
  }

  /// Re-reads the active provider config from storage.
  Future<void> reload() async {
    final repository = ref.read(llmSettingsRepositoryProvider);
    try {
      final config = await repository.getActiveProviderConfig();
      if (!ref.mounted) {
        return;
      }
      state = AsyncData(config);
    } catch (error, stackTrace) {
      debugPrint(
        'ActiveLlmProviderNotifier.reload failed: $error\n$stackTrace',
      );
    }
  }

  /// Persists [id] as the active provider and refreshes the displayed config.
  Future<void> selectProvider(LlmProviderId id) async {
    final repository = ref.read(llmSettingsRepositoryProvider);
    try {
      await repository.setActiveProviderId(id);
    } catch (error, stackTrace) {
      debugPrint(
        'ActiveLlmProviderNotifier.selectProvider failed: '
        '$error\n$stackTrace',
      );
    }
    if (!ref.mounted) {
      return;
    }
    await reload();
  }
}

final activeLlmProviderProvider =
    AsyncNotifierProvider<ActiveLlmProviderNotifier, LlmProviderConfig>(
      ActiveLlmProviderNotifier.new,
    );

/// Monitor config persisted in `shared_preferences` and pushed to the
/// foreground service whenever it changes.
class MonitorConfigNotifier extends AsyncNotifier<MonitorConfig> {
  @override
  Future<MonitorConfig> build() {
    return ref.watch(monitorConfigRepositoryProvider).loadConfig();
  }

  /// Updates in-memory state, persists [config] and, when the foreground
  /// service is wired, applies the new settings via
  /// [BackgroundMonitorService.startOrUpdateService].
  ///
  /// Never throws; platform channel failures are logged and ignored.
  Future<void> updateConfig(MonitorConfig config) async {
    if (!ref.mounted) {
      return;
    }
    final repository = ref.read(monitorConfigRepositoryProvider);
    final service = BackgroundMonitorService.instance;
    state = AsyncData(config);

    try {
      await repository.saveConfig(config);
    } catch (error, stackTrace) {
      debugPrint(
        'MonitorConfigNotifier: saveConfig failed: $error\n$stackTrace',
      );
    }
    if (service == null) {
      return;
    }
    try {
      await service.startOrUpdateService(config);
    } catch (error, stackTrace) {
      debugPrint(
        'MonitorConfigNotifier: startOrUpdateService failed: '
        '$error\n$stackTrace',
      );
    }
  }
}

final monitorConfigProvider =
    AsyncNotifierProvider<MonitorConfigNotifier, MonitorConfig>(
      MonitorConfigNotifier.new,
    );

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// Tab 3: monitor polling/threshold settings and BYOK LLM configuration.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const List<int> _intervalOptions = <int>[5, 15, 30, 60];
  static const double _rapidMin = 0.5;
  static const double _rapidMax = 5.0;
  static const double _dailyMin = 1.0;
  static const double _dailyMax = 10.0;
  static const Duration _connectionTimeout = Duration(seconds: 15);

  static final RegExp _bearerToken = RegExp(r'Bearer\s+[A-Za-z0-9._\-]+');
  static final RegExp _trailingSlashes = RegExp(r'/+$');

  final Dio _dio = Dio();

  ProviderSubscription<AsyncValue<MonitorConfig>>? _monitorSubscription;

  MonitorConfig _monitorConfig = const MonitorConfig();
  bool _inInitState = false;
  final TextEditingController _takeProfitController = TextEditingController();
  final TextEditingController _stopLossController = TextEditingController();
  String? _monitorError;

  LlmProviderId _selectedProvider = LlmProviderId.deepseek;
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _customBaseUrlController =
      TextEditingController();
  final TextEditingController _customModelNameController =
      TextEditingController();
  bool _obscureApiKey = true;
  bool _llmUserInteracted = false;
  bool _isSavingLlmConfig = false;
  bool _isTestingConnection = false;

  bool _connectionSucceeded = false;
  String? _connectionMessage;
  String? _llmError;

  @override
  void initState() {
    super.initState();
    _inInitState = true;
    _monitorSubscription = ref.listenManual<AsyncValue<MonitorConfig>>(
      monitorConfigProvider,
      (previous, next) {
        final config = next.value;
        if (config != null) {
          _applyLoadedMonitorConfig(config);
        }
      },
      fireImmediately: true,
    );
    _inInitState = false;
    unawaited(_loadLlmSettings());
  }

  @override
  void dispose() {
    _monitorSubscription?.close();
    _takeProfitController.dispose();
    _stopLossController.dispose();
    _apiKeyController.dispose();
    _customBaseUrlController.dispose();
    _customModelNameController.dispose();
    _dio.close();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Monitor settings
  // -------------------------------------------------------------------------

  void _applyLoadedMonitorConfig(MonitorConfig config) {
    _monitorConfig = config;
    _syncMonitorControllers(config);
    if (!_inInitState && mounted) {
      setState(() {});
    }
  }

  void _syncMonitorControllers(MonitorConfig config) {
    final takeProfit = _formatEditablePercent(config.takeProfitPct);
    final stopLoss = _formatEditablePercent(config.stopLossPct);
    if (_takeProfitController.text != takeProfit) {
      _takeProfitController.text = takeProfit;
    }
    if (_stopLossController.text != stopLoss) {
      _stopLossController.text = stopLoss;
    }
  }

  static String _formatEditablePercent(double value) {
    if (!value.isFinite) {
      return '';
    }
    return value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  MonitorConfig _composeMonitorConfig({
    int? intervalMinutes,
    bool? onlyTradingHours,
    double? rapidMoveThresholdPct,
    double? dailyMoveThresholdPct,
    double? takeProfitPct,
    double? stopLossPct,
  }) {
    final parsedTakeProfit =
        takeProfitPct ?? double.tryParse(_takeProfitController.text.trim());
    final parsedStopLoss =
        stopLossPct ?? double.tryParse(_stopLossController.text.trim());
    return MonitorConfig(
      intervalMinutes: intervalMinutes ?? _monitorConfig.intervalMinutes,
      onlyTradingHours: onlyTradingHours ?? _monitorConfig.onlyTradingHours,
      rapidMoveThresholdPct:
          rapidMoveThresholdPct ?? _monitorConfig.rapidMoveThresholdPct,
      dailyMoveThresholdPct:
          dailyMoveThresholdPct ?? _monitorConfig.dailyMoveThresholdPct,
      takeProfitPct: parsedTakeProfit != null && parsedTakeProfit.isFinite
          ? parsedTakeProfit
          : _monitorConfig.takeProfitPct,
      stopLossPct: parsedStopLoss != null && parsedStopLoss.isFinite
          ? parsedStopLoss
          : _monitorConfig.stopLossPct,
    );
  }

  Future<void> _persistMonitorConfig(
    MonitorConfig config, {
    bool showFeedback = false,
  }) async {
    final notifier = ref.read(monitorConfigProvider.notifier);
    setState(() {
      _monitorConfig = config;
      _monitorError = null;
    });
    try {
      await notifier.updateConfig(config);
    } catch (error, stackTrace) {
      debugPrint('SettingsScreen: updateConfig failed: $error\n$stackTrace');
      if (mounted) {
        setState(() => _monitorError = '保存监控配置失败，请重试');
      }
      return;
    }
    if (!mounted || !showFeedback) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('监控设置已保存')));
  }

  Future<void> _handleSaveThresholdInputs() async {
    final takeProfit = double.tryParse(_takeProfitController.text.trim());
    final stopLoss = double.tryParse(_stopLossController.text.trim());
    if (takeProfit == null || !takeProfit.isFinite || takeProfit <= 0) {
      setState(() => _monitorError = '止盈线请输入大于 0 的百分比数值，如 12');
      return;
    }
    if (stopLoss == null || !stopLoss.isFinite || stopLoss >= 0) {
      setState(() => _monitorError = '止损线请输入小于 0 的百分比数值，如 -8');
      return;
    }
    final config = _composeMonitorConfig(
      takeProfitPct: takeProfit,
      stopLossPct: stopLoss,
    );
    await _persistMonitorConfig(config, showFeedback: true);
  }

  static double _roundToStep(double value, double step) {
    return (value / step).round() * step;
  }

  // -------------------------------------------------------------------------
  // LLM settings
  // -------------------------------------------------------------------------

  Future<void> _loadLlmSettings() async {
    final repository = ref.read(llmSettingsRepositoryProvider);
    try {
      final activeId = await repository.getActiveProviderId();
      final apiKey = await repository.getApiKey(activeId) ?? '';
      final customBaseUrl = await repository.getCustomBaseUrl();
      final customModelName = await repository.getCustomModelName();
      if (!mounted) {
        return;
      }
      setState(() {
        if (!_llmUserInteracted) {
          _selectedProvider = activeId;
          _apiKeyController.text = apiKey;
        }
        if (_customBaseUrlController.text.isEmpty) {
          _customBaseUrlController.text = customBaseUrl;
        }
        if (_customModelNameController.text.isEmpty) {
          _customModelNameController.text = customModelName;
        }
      });
    } catch (error, stackTrace) {
      debugPrint(
        'SettingsScreen: load LLM settings failed: $error\n$stackTrace',
      );
    }
  }

  /// Waits for any in-flight initial load of [activeLlmProviderProvider] so it
  /// cannot overwrite state written by a subsequent select/save operation.
  Future<void> _settleActiveLlmProvider() async {
    try {
      await ref.read(activeLlmProviderProvider.future);
    } catch (error, stackTrace) {
      debugPrint(
        'SettingsScreen: initial active provider load failed: '
        '$error\n$stackTrace',
      );
    }
  }

  Future<void> _handleSelectProvider(LlmProviderId id) async {
    final repository = ref.read(llmSettingsRepositoryProvider);
    final providerNotifier = ref.read(activeLlmProviderProvider.notifier);
    _llmUserInteracted = true;
    setState(() {
      _selectedProvider = id;
      _obscureApiKey = true;
      _llmError = null;
      _connectionMessage = null;
    });

    String? apiKey;
    try {
      apiKey = await repository.getApiKey(id);
    } catch (error, stackTrace) {
      debugPrint('SettingsScreen: getApiKey failed: $error\n$stackTrace');
      apiKey = null;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _apiKeyController.text = apiKey ?? '';
    });
    await _settleActiveLlmProvider();
    if (!mounted) {
      return;
    }
    await providerNotifier.selectProvider(id);
  }

  Future<void> _handleSaveLlmConfig() async {
    if (_isSavingLlmConfig) {
      return;
    }
    final providerId = _selectedProvider;
    final apiKey = _apiKeyController.text.trim();
    final baseUrl = _customBaseUrlController.text.trim();
    final modelName = _customModelNameController.text.trim();
    if (providerId == LlmProviderId.custom) {
      if (baseUrl.isEmpty) {
        setState(() => _llmError = '请填写自定义 Base URL');
        return;
      }
      if (modelName.isEmpty) {
        setState(() => _llmError = '请填写自定义模型名称');
        return;
      }
    }

    final repository = ref.read(llmSettingsRepositoryProvider);
    final providerNotifier = ref.read(activeLlmProviderProvider.notifier);
    setState(() {
      _isSavingLlmConfig = true;
      _llmError = null;
    });

    try {
      await _settleActiveLlmProvider();
      await repository.setActiveProviderId(providerId);
      await repository.setApiKey(providerId, apiKey);
      if (providerId == LlmProviderId.custom) {
        await repository.setCustomBaseUrl(baseUrl);
        await repository.setCustomModelName(modelName);
      }
      await providerNotifier.reload();
      if (!mounted) {
        return;
      }
      setState(() {
        _isSavingLlmConfig = false;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('大模型配置已保存')));
    } catch (error, stackTrace) {
      debugPrint('SettingsScreen: save LLM config failed: $error\n$stackTrace');
      if (!mounted) {
        return;
      }
      setState(() {
        _isSavingLlmConfig = false;
        _llmError = '保存失败，请重试';
      });
    }
  }

  Future<void> _handleTestConnection() async {
    if (_isTestingConnection) {
      return;
    }
    final providerId = _selectedProvider;
    final preset = llmPresetById(providerId);
    final apiKey = _apiKeyController.text.trim();
    var baseUrl = preset.baseUrl.trim();
    var modelName = preset.modelName.trim();
    if (providerId == LlmProviderId.custom) {
      baseUrl = _customBaseUrlController.text.trim();
      modelName = _customModelNameController.text.trim();
    }

    if (apiKey.isEmpty) {
      setState(() {
        _connectionSucceeded = false;
        _connectionMessage = '请先输入 API Key';
      });
      return;
    }
    if (baseUrl.isEmpty) {
      setState(() {
        _connectionSucceeded = false;
        _connectionMessage = '请先填写 Base URL';
      });
      return;
    }
    if (modelName.isEmpty) {
      setState(() {
        _connectionSucceeded = false;
        _connectionMessage = '请先填写模型名称';
      });
      return;
    }

    setState(() {
      _isTestingConnection = true;
      _connectionMessage = null;
    });

    final normalizedBaseUrl = baseUrl.replaceFirst(_trailingSlashes, '');
    final stopwatch = Stopwatch()..start();
    var success = false;
    String message;
    try {
      final response = await _dio.post<dynamic>(
        '$normalizedBaseUrl/chat/completions',
        data: <String, dynamic>{
          'model': modelName,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': 'ping'},
          ],
          'max_tokens': 1,
          'stream': false,
        },
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          connectTimeout: _connectionTimeout,
          sendTimeout: _connectionTimeout,
          receiveTimeout: _connectionTimeout,
        ),
      );
      final content = _extractAssistantContent(response.data);
      if (content != null) {
        success = true;
        message = '连接成功，模型 $modelName 已响应';
      } else {
        success = false;
        message = '连接失败：响应格式异常（缺少 choices[0].message.content）';
      }
    } on DioException catch (error) {
      success = false;
      final status = error.response?.statusCode;
      final serverMessage = _extractServerErrorMessage(error.response?.data);
      if (status != null) {
        final detail = serverMessage == null || serverMessage.isEmpty
            ? ''
            : '（${_truncate(serverMessage, 120)}）';
        message = '连接失败：HTTP $status$detail';
      } else {
        message = '连接失败：${_describeDioErrorType(error.type)}';
      }
    } catch (error) {
      success = false;
      message = '连接失败：${error.runtimeType}';
    } finally {
      stopwatch.stop();
    }

    final elapsedText = _formatElapsed(stopwatch.elapsedMilliseconds);
    final finalMessage = _sanitizeErrorMessage(
      '$message（耗时 $elapsedText）',
      apiKey,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _isTestingConnection = false;
      _connectionSucceeded = success;
      _connectionMessage = finalMessage;
    });
  }

  static String? _extractAssistantContent(dynamic data) {
    Object? payload = data;
    if (payload is String) {
      try {
        payload = jsonDecode(payload);
      } catch (_) {
        return null;
      }
    }
    if (payload is! Map) {
      return null;
    }
    final choices = payload['choices'];
    if (choices is! List || choices.isEmpty) {
      return null;
    }
    final first = choices.first;
    if (first is! Map) {
      return null;
    }
    final message = first['message'];
    if (message is! Map) {
      return null;
    }
    final content = message['content'];
    if (content is String) {
      return content;
    }
    if (content is List) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is String) {
          buffer.write(part);
        } else if (part is Map && part['text'] is String) {
          buffer.write(part['text']);
        }
      }
      return buffer.toString();
    }
    return null;
  }

  static String? _extractServerErrorMessage(Object? data) {
    Object? payload = data;
    if (payload is String) {
      try {
        payload = jsonDecode(payload);
      } catch (_) {
        return null;
      }
    }
    if (payload is! Map) {
      return null;
    }
    final error = payload['error'];
    if (error is Map && error['message'] is String) {
      return (error['message'] as String).trim();
    }
    if (error is String) {
      return error.trim();
    }
    final message = payload['message'];
    if (message is String) {
      return message.trim();
    }
    return null;
  }

  static String _describeDioErrorType(DioExceptionType type) {
    switch (type) {
      case DioExceptionType.connectionTimeout:
        return '连接超时';
      case DioExceptionType.sendTimeout:
        return '发送超时';
      case DioExceptionType.receiveTimeout:
        return '响应超时';
      case DioExceptionType.transformTimeout:
        return '响应解析超时';
      case DioExceptionType.badCertificate:
        return '证书校验失败';
      case DioExceptionType.badResponse:
        return '响应异常';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.connectionError:
        return '网络连接失败';
      case DioExceptionType.unknown:
        return '网络异常';
    }
  }

  static String _truncate(String text, int maxLength) {
    if (text.length <= maxLength) {
      return text;
    }
    return '${text.substring(0, maxLength)}…';
  }

  static String _formatElapsed(int milliseconds) {
    if (milliseconds < 1000) {
      return '${milliseconds}ms';
    }
    return '${(milliseconds / 1000).toStringAsFixed(2)}s';
  }

  static String _sanitizeErrorMessage(String message, String apiKey) {
    var sanitized = message;
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isNotEmpty) {
      sanitized = sanitized.replaceAll(trimmedKey, '***');
    }
    return sanitized.replaceAll(_bearerToken, 'Bearer ***');
  }

  String _activeModelSummary() {
    final preset = llmPresetById(_selectedProvider);
    if (_selectedProvider == LlmProviderId.custom) {
      final model = _customModelNameController.text.trim();
      if (model.isEmpty) {
        return '自定义（未填写模型名）';
      }
      return '自定义 · $model';
    }
    return '${preset.displayName} · ${preset.modelName}';
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildMonitorSection(theme),
            _buildLlmSection(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildMonitorSection(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(color: neutral);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _SectionTitle(
              icon: Icons.schedule,
              title: '监控设置',
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text('轮询间隔', style: labelStyle),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final minutes in _intervalOptions)
                  ChoiceChip(
                    key: ValueKey<String>('interval-$minutes'),
                    label: Text('$minutes分钟'),
                    selected: _monitorConfig.intervalMinutes == minutes,
                    onSelected: (selected) {
                      if (!selected) {
                        return;
                      }
                      unawaited(
                        _persistMonitorConfig(
                          _composeMonitorConfig(intervalMinutes: minutes),
                        ),
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              key: const ValueKey<String>('only-trading-hours-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('仅在A股交易时段运行'),
              subtitle: const Text('休市期间自动休眠，不轮询行情'),
              value: _monitorConfig.onlyTradingHours,
              onChanged: (value) {
                unawaited(
                  _persistMonitorConfig(
                    _composeMonitorConfig(onlyTradingHours: value),
                  ),
                );
              },
            ),
            const Divider(height: 24),
            _ThresholdSlider(
              key: const ValueKey<String>('rapid-move-slider'),
              title: '15分钟急涨急跌阈值',
              valueText:
                  '±${_monitorConfig.rapidMoveThresholdPct.toStringAsFixed(1)}%',
              value: _monitorConfig.rapidMoveThresholdPct
                  .clamp(_rapidMin, _rapidMax)
                  .toDouble(),
              min: _rapidMin,
              max: _rapidMax,
              divisions: 45,
              onChanged: (value) {
                final normalized = _roundToStep(value, 0.1);
                setState(() {
                  _monitorConfig = _composeMonitorConfig(
                    rapidMoveThresholdPct: normalized,
                  );
                });
              },
              onChangeEnd: (value) {
                final normalized = _roundToStep(value, 0.1);
                unawaited(
                  _persistMonitorConfig(
                    _composeMonitorConfig(rapidMoveThresholdPct: normalized),
                  ),
                );
              },
            ),
            const SizedBox(height: 8),
            _ThresholdSlider(
              key: const ValueKey<String>('daily-move-slider'),
              title: '日内累计波动阈值',
              valueText:
                  '±${_monitorConfig.dailyMoveThresholdPct.toStringAsFixed(1)}%',
              value: _monitorConfig.dailyMoveThresholdPct
                  .clamp(_dailyMin, _dailyMax)
                  .toDouble(),
              min: _dailyMin,
              max: _dailyMax,
              divisions: 18,
              onChanged: (value) {
                final normalized = _roundToStep(value, 0.5);
                setState(() {
                  _monitorConfig = _composeMonitorConfig(
                    dailyMoveThresholdPct: normalized,
                  );
                });
              },
              onChangeEnd: (value) {
                final normalized = _roundToStep(value, 0.5);
                unawaited(
                  _persistMonitorConfig(
                    _composeMonitorConfig(dailyMoveThresholdPct: normalized),
                  ),
                );
              },
            ),
            const Divider(height: 24),
            Text('止盈 / 止损线（相对成本价）', style: labelStyle),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('take-profit-field'),
                    controller: _takeProfitController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-.]')),
                    ],
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: '止盈线 (%)',
                      hintText: '如 12',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('stop-loss-field'),
                    controller: _stopLossController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-.]')),
                    ],
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => unawaited(_handleSaveThresholdInputs()),
                    decoration: const InputDecoration(
                      labelText: '止损线 (%)',
                      hintText: '如 -8',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            if (_monitorError != null) ...<Widget>[
              const SizedBox(height: 10),
              _InlineMessage(message: _monitorError!, isError: true),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                key: const ValueKey<String>('save-monitor-button'),
                onPressed: () => unawaited(_handleSaveThresholdInputs()),
                icon: const Icon(Icons.save_outlined),
                label: const Text('保存监控设置'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLlmSection(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(color: neutral);
    final preset = llmPresetById(_selectedProvider);
    final isCustom = _selectedProvider == LlmProviderId.custom;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _SectionTitle(
              icon: Icons.smart_toy_outlined,
              title: '大模型配置（BYOK）',
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 6),
            Text('API Key 仅保存在本机安全存储中，不会上传到任何第三方服务器。', style: labelStyle),
            const SizedBox(height: 12),
            Text('模型厂商', style: labelStyle),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final provider in llmPresets)
                  ChoiceChip(
                    key: ValueKey<String>('provider-${provider.id.name}'),
                    label: Text(provider.displayName),
                    selected: _selectedProvider == provider.id,
                    onSelected: (selected) {
                      if (!selected || _selectedProvider == provider.id) {
                        return;
                      }
                      unawaited(_handleSelectProvider(provider.id));
                    },
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text('当前模型：${_activeModelSummary()}', style: labelStyle),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('api-key-field'),
              controller: _apiKeyController,
              obscureText: _obscureApiKey,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'API Key',
                hintText: '请输入 ${preset.displayName} 的 API Key',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: _obscureApiKey ? '显示 API Key' : '隐藏 API Key',
                  icon: Icon(
                    _obscureApiKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () {
                    setState(() => _obscureApiKey = !_obscureApiKey);
                  },
                ),
              ),
            ),
            if (isCustom) ...<Widget>[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey<String>('custom-base-url-field'),
                controller: _customBaseUrlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '自定义 Base URL',
                  hintText: '如 https://api.example.com/v1',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (mounted) {
                    setState(() {});
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey<String>('custom-model-field'),
                controller: _customModelNameController,
                decoration: const InputDecoration(
                  labelText: '自定义模型名称',
                  hintText: '如 your-model-name',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (mounted) {
                    setState(() {});
                  }
                },
              ),
            ],
            if (_llmError != null) ...<Widget>[
              const SizedBox(height: 10),
              _InlineMessage(message: _llmError!, isError: true),
            ],
            if (_connectionMessage != null) ...<Widget>[
              const SizedBox(height: 10),
              _InlineMessage(
                message: _connectionMessage!,
                isError: !_connectionSucceeded,
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey<String>('test-connection-button'),
                    onPressed: _isTestingConnection
                        ? null
                        : () => unawaited(_handleTestConnection()),
                    icon: _isTestingConnection
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_tethering_outlined),
                    label: Text(_isTestingConnection ? '测试中…' : '测试连通性'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    key: const ValueKey<String>('save-llm-button'),
                    onPressed: _isSavingLlmConfig
                        ? null
                        : () => unawaited(_handleSaveLlmConfig()),
                    icon: _isSavingLlmConfig
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(_isSavingLlmConfig ? '保存中…' : '保存配置'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({
    required this.icon,
    required this.title,
    required this.color,
  });

  final IconData icon;
  final String title;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: <Widget>[
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 8),
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _ThresholdSlider extends StatelessWidget {
  const _ThresholdSlider({
    super.key,
    required this.title,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String title;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Text(
              valueText,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          label: valueText,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd,
        ),
      ],
    );
  }
}

class _InlineMessage extends StatelessWidget {
  const _InlineMessage({required this.message, required this.isError});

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
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            isError ? Icons.error_outline : Icons.check_circle_outline,
            size: 18,
            color: foreground,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(color: foreground)),
          ),
        ],
      ),
    );
  }
}
