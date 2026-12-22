import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/llm_presets.dart';
import '../../../core/services/speech_service.dart';
import '../../monitor/data/subscription_repository.dart';
import '../../monitor/domain/monitor_config.dart';
import '../../monitor/presentation/alert_history_screen.dart';
import '../../monitor/presentation/monitor_config_provider.dart';
import '../../settings/data/font_scale_repository.dart';
import '../../settings/presentation/config_transfer_section.dart';
import '../../settings/presentation/font_scale_provider.dart';
import '../../sim_trading/data/ai_sim_settings_repository.dart';
import '../../sim_trading/presentation/ai_sim_screen.dart';
import '../data/llm_settings_repository.dart';
import '../domain/llm_provider_config.dart';
import 'collapsible_section.dart';
import '../../help/presentation/help_screen.dart';

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

/// BYOK LLM settings repository. Override in tests with an in-memory
/// implementation to avoid touching `flutter_secure_storage`.
final llmSettingsRepositoryProvider = Provider<LlmSettingsRepository>((ref) {
  return LlmSettingsRepository();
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

/// Revision counter bumped by external writers of LLM settings (e.g. the
/// config import flow) so the settings screen reloads its local controllers
/// and reflects changes immediately instead of only after a restart.
class LlmSettingsRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state = state + 1;
}

final llmSettingsRevisionProvider =
    NotifierProvider<LlmSettingsRevisionNotifier, int>(
      LlmSettingsRevisionNotifier.new,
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
  ProviderSubscription<int>? _llmRevisionSubscription;

  MonitorConfig _monitorConfig = const MonitorConfig();
  bool _inInitState = false;
  final TextEditingController _takeProfitController = TextEditingController();
  final TextEditingController _stopLossController = TextEditingController();
  String? _monitorError;

  bool _announceNotifyEnabled = false;
  bool _researchNotifyEnabled = false;
  bool _autoReviewEnabled = false;
  bool _alertAiInsightEnabled = true;
  bool _alertSpeechEnabled = false;
  bool _aiSimEnabled = false;
  String _autoReviewTime = '16:00';
  final SpeechService _speechService = SpeechService();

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
    _llmRevisionSubscription = ref.listenManual<int>(
      llmSettingsRevisionProvider,
      (previous, next) {
        if (previous != null && next > previous) {
          unawaited(_loadLlmSettings(force: true));
        }
      },
    );
    _inInitState = false;
    unawaited(_loadLlmSettings());
    unawaited(_loadSubscriptionSettings());
  }

  Future<void> _loadSubscriptionSettings() async {
    final repository = SubscriptionRepository();
    try {
      final values = await Future.wait<Object>(<Future<Object>>[
        repository.isAnnounceNotifyEnabled(),
        repository.isResearchNotifyEnabled(),
        repository.isAutoReviewEnabled(),
        repository.getAutoReviewTime(),
        repository.isAlertAiInsightEnabled(),
        repository.isAlertSpeechEnabled(),
        AiSimSettingsRepository().isEnabled(),
      ]);
      if (!mounted) {
        return;
      }
      setState(() {
        _announceNotifyEnabled = values[0] as bool;
        _researchNotifyEnabled = values[1] as bool;
        _autoReviewEnabled = values[2] as bool;
        _autoReviewTime = values[3] as String;
        _alertAiInsightEnabled = values[4] as bool;
        _alertSpeechEnabled = values[5] as bool;
        _aiSimEnabled = values[6] as bool;
      });
    } catch (error, stackTrace) {
      debugPrint('SettingsScreen: load subscription settings failed: '
          '$error\n$stackTrace');
    }
  }

  Future<void> _setAnnounceNotify(bool value) async {
    setState(() => _announceNotifyEnabled = value);
    await SubscriptionRepository().setAnnounceNotifyEnabled(value);
  }

  Future<void> _setResearchNotify(bool value) async {
    setState(() => _researchNotifyEnabled = value);
    await SubscriptionRepository().setResearchNotifyEnabled(value);
  }

  Future<void> _setAlertAiInsight(bool value) async {
    setState(() => _alertAiInsightEnabled = value);
    await SubscriptionRepository().setAlertAiInsightEnabled(value);
  }

  Future<void> _setAlertSpeech(bool value) async {
    setState(() => _alertSpeechEnabled = value);
    await SubscriptionRepository().setAlertSpeechEnabled(value);
  }

  Future<void> _setAiSimEnabled(bool value) async {
    setState(() => _aiSimEnabled = value);
    await AiSimSettingsRepository().setEnabled(value);
  }

  Future<void> _toggleTestSpeech() async {
    if (_speechService.speaking.value) {
      await _speechService.stop();
      return;
    }
    final ok = await _speechService.speak(
      '灵犀盘语音播报测试。触发预警时,我会像这样朗读提醒内容。',
    );
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? '语音播报正常。若没有听到声音,请检查系统媒体音量。'
                : '语音播报失败:请检查系统是否安装了可用的 TTS 语音引擎'
                    '(设置 → 辅助功能 → 文字转语音)并下载中文语音包。',
          ),
        ),
      );
  }

  Future<void> _setAutoReviewEnabled(bool value) async {
    setState(() => _autoReviewEnabled = value);
    await SubscriptionRepository().setAutoReviewEnabled(value);
  }

  Future<void> _pickAutoReviewTime() async {
    final initial = _parseHhMm(_autoReviewTime);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initial.$1, minute: initial.$2),
    );
    if (picked == null || !mounted) {
      return;
    }
    final hhmm =
        '${picked.hour.toString().padLeft(2, '0')}:'
        '${picked.minute.toString().padLeft(2, '0')}';
    setState(() => _autoReviewTime = hhmm);
    await SubscriptionRepository().setAutoReviewTime(hhmm);
  }

  static (int, int) _parseHhMm(String raw) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(raw.trim());
    if (match == null) {
      return (16, 0);
    }
    return (int.tryParse(match.group(1)!) ?? 16, int.tryParse(match.group(2)!) ?? 0);
  }

  @override
  void dispose() {
    _monitorSubscription?.close();
    _llmRevisionSubscription?.close();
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

  /// Resets the monitor settings (interval, thresholds, trading-hours switch)
  /// back to their defaults after a confirmation.
  Future<void> _handleResetMonitorDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('恢复默认监控设置?'),
        content: const Text(
          '将恢复轮询间隔 15 分钟、仅交易时段轮询、急涨急跌 1.5%、'
          '日内波动 3%、止盈 12%、止损 -8%。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    const defaults = MonitorConfig();
    _takeProfitController.text = defaults.takeProfitPct.toString();
    _stopLossController.text = defaults.stopLossPct.toString();
    await _persistMonitorConfig(defaults, showFeedback: true);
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

  Future<void> _loadLlmSettings({bool force = false}) async {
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
        // `force` is used after a config import, which intentionally
        // overwrites storage even when the user already edited fields here.
        if (!_llmUserInteracted || force) {
          _selectedProvider = activeId;
          _apiKeyController.text = apiKey;
        }
        if (_customBaseUrlController.text.isEmpty || force) {
          _customBaseUrlController.text = customBaseUrl;
        }
        if (_customModelNameController.text.isEmpty || force) {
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
            _buildAiSimSection(theme),
            _buildDisplaySection(theme),
            _buildLlmSection(theme),
            _buildSubscriptionSection(theme),
            const ConfigTransferSection(),
            CollapsibleSection(
              key: const ValueKey<String>('section-tools'),
              icon: Icons.build_outlined,
              title: '工具',
              child: Column(
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.notifications_outlined),
                    title: const Text('预警记录'),
                    subtitle: const Text('查看历史急涨急跌、止盈止损等预警'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const AlertHistoryScreen(),
                        ),
                      );
                    },
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.help_outline),
                    title: const Text('帮助与使用说明'),
                    subtitle: const Text('功能总览、使用方式与常见问题'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const HelpScreen(),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMonitorSection(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(color: neutral);
    return CollapsibleSection(
      key: const ValueKey<String>('section-monitor'),
      icon: Icons.schedule,
      title: '监控设置',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SizedBox(height: 2),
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
              title: '${_monitorConfig.intervalMinutes}分钟急涨急跌阈值',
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
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton.icon(
                  key: const ValueKey<String>('reset-monitor-button'),
                  onPressed: () => unawaited(_handleResetMonitorDefaults()),
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('恢复默认设置'),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('save-monitor-button'),
                  onPressed: () => unawaited(_handleSaveThresholdInputs()),
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存监控设置'),
                ),
              ],
            ),
          ],
        ),
    );
  }

  /// AI paper-trading settings: master switch + shortcut to the account page.
  Widget _buildAiSimSection(ThemeData theme) {
    return CollapsibleSection(
      key: const ValueKey<String>('section-ai-sim'),
      icon: Icons.auto_graph,
      title: 'AI 自主模拟盘',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SizedBox(height: 2),
          SwitchListTile(
            key: const ValueKey<String>('ai-sim-enabled-switch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('开启 AI 自主模拟盘'),
            subtitle: const Text(
              '开启后，每个轮询周期（仅 A 股交易时段）由 AI 自动决定买入 / 卖出；'
              '本金 10 万虚拟资金，决策使用已配置的大模型，会消耗少量 token',
            ),
            value: _aiSimEnabled,
            onChanged: (value) => unawaited(_setAiSimEnabled(value)),
          ),
          ListTile(
            key: const ValueKey<String>('open-ai-sim-tile'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.show_chart),
            title: const Text('查看 AI 自主模拟盘'),
            subtitle: const Text('AI 持仓、交易记录与盈亏曲线'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const AiSimScreen()),
              );
            },
          ),
        ],
      ),
    );
  }

  /// Display settings: global font scale, applied immediately.
  Widget _buildDisplaySection(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final scale =
        ref.watch(fontScaleProvider).value ?? FontScaleRepository.defaultScale;
    return CollapsibleSection(
      key: const ValueKey<String>('section-display'),
      icon: Icons.text_fields,
      title: '显示',
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('字体大小', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '立即生效，只放大文字、不影响布局',
              style: theme.textTheme.bodySmall?.copyWith(color: neutral),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final preset in FontScaleRepository.presets)
                  ChoiceChip(
                    key: ValueKey<String>(
                      'font-scale-${preset.toStringAsFixed(2)}',
                    ),
                    label: Text(_fontScaleLabel(preset)),
                    selected: (scale - preset).abs() < 0.001,
                    onSelected: (_) =>
                        ref.read(fontScaleProvider.notifier).setScale(preset),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _fontScaleLabel(double scale) {
    if (scale < 0.9) {
      return '小';
    }
    if (scale < 1.05) {
      return '标准';
    }
    if (scale < 1.25) {
      return '大';
    }
    return '特大';
  }

  Widget _buildSubscriptionSection(ThemeData theme) {
    return CollapsibleSection(
      key: const ValueKey<String>('section-subscription'),
      icon: Icons.notifications_active_outlined,
      title: '订阅与推送',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SizedBox(height: 2),
            SwitchListTile(
              key: const ValueKey<String>('announce-notify-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('持仓公告推送'),
              subtitle: const Text(
                '持仓个股发布新公告时通知;首次开启会静默建立基线,只推送之后的新公告',
              ),
              value: _announceNotifyEnabled,
              onChanged: (value) => unawaited(_setAnnounceNotify(value)),
            ),
            SwitchListTile(
              key: const ValueKey<String>('research-notify-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('研报推送'),
              subtitle: const Text('持仓个股出现新研报时通知(评级/机构/标题)'),
              value: _researchNotifyEnabled,
              onChanged: (value) => unawaited(_setResearchNotify(value)),
            ),
            SwitchListTile(
              key: const ValueKey<String>('ai-insight-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('AI 异动解读'),
              subtitle: const Text(
                '急涨急跌预警后,AI 结合最新资讯分析原因并追加推送解读'
                '(每只股票每小时最多一次;需要已配置 API Key)',
              ),
              value: _alertAiInsightEnabled,
              onChanged: (value) => unawaited(_setAlertAiInsight(value)),
            ),
            SwitchListTile(
              key: const ValueKey<String>('alert-speech-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('语音播报预警'),
              subtitle: const Text(
                '触发急涨急跌、止盈止损等预警时,用系统语音朗读提醒内容',
              ),
              value: _alertSpeechEnabled,
              onChanged: (value) => unawaited(_setAlertSpeech(value)),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: _speechService.speaking,
              builder: (context, isSpeaking, _) => TextButton.icon(
                key: const ValueKey<String>('speech-test-button'),
                onPressed: () => unawaited(_toggleTestSpeech()),
                icon: Icon(
                  isSpeaking
                      ? Icons.stop_circle_outlined
                      : Icons.volume_up_outlined,
                  size: 18,
                ),
                label: Text(isSpeaking ? '停止播报' : '播放测试语音'),
              ),
            ),
            const Divider(height: 20),
            SwitchListTile(
              key: const ValueKey<String>('auto-review-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('每日自动复盘'),
              subtitle: const Text(
                '收盘后自动生成 AI 复盘报告并推送;需要已配置大模型 API Key',
              ),
              value: _autoReviewEnabled,
              onChanged: (value) => unawaited(_setAutoReviewEnabled(value)),
            ),
            ListTile(
              key: const ValueKey<String>('auto-review-time-tile'),
              contentPadding: EdgeInsets.zero,
              enabled: _autoReviewEnabled,
              title: const Text('复盘时间'),
              trailing: Text(
                _autoReviewTime,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              onTap: _autoReviewEnabled
                  ? () => unawaited(_pickAutoReviewTime())
                  : null,
            ),
          ],
        ),
    );
  }

  Widget _buildLlmSection(ThemeData theme) {
    final neutral = theme.colorScheme.onSurfaceVariant;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(color: neutral);
    final preset = llmPresetById(_selectedProvider);
    final isCustom = _selectedProvider == LlmProviderId.custom;

    return CollapsibleSection(
      key: const ValueKey<String>('section-llm'),
      icon: Icons.smart_toy_outlined,
      title: '大模型配置（BYOK）',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SizedBox(height: 2),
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
