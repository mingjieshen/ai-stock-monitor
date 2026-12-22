import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/speech_service.dart';
import '../../../core/utils/trading_hours_checker.dart';
import '../../ai_advisor/data/llm_settings_repository.dart';
import '../../ai_advisor/data/market_news_client.dart';
import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/domain/diagnosis_report.dart';
import '../../market/data/eastmoney_market_client.dart';
import '../../portfolio/data/portfolio_repository.dart';
import '../../portfolio/data/tencent_quote_client.dart';
import '../../portfolio/domain/holding.dart';
import '../../portfolio/domain/quote.dart';
import '../../sim_trading/data/ai_sim_repository.dart';
import '../../sim_trading/data/ai_sim_settings_repository.dart';
import '../../sim_trading/data/sim_repository.dart';
import '../../sim_trading/domain/sim_engine.dart';
import '../../sim_trading/services/ai_sim_trader.dart';
import '../../skills/data/analysis_framework.dart';
import '../../skills/data/skill_repository.dart';
import '../data/subscription_repository.dart';
import '../domain/alert_event.dart';
import '../domain/auto_review_scheduler.dart';
import '../domain/monitor_config.dart';
import '../domain/volatility_evaluator.dart';
import 'alert_insight_service.dart';
import 'notification_service.dart';

/// Title of the persistent foreground-service notification.
const String _notificationTitle = '灵犀盘';

/// Notification text shown while outside A-share trading sessions.
const String _offHoursNotificationText = '休市中，等待下一交易时段';

/// Channel used by the persistent foreground-service notification.
const String _serviceChannelId = 'stock_monitor_foreground';
const String _serviceChannelName = '盯盘运行中';
const String _serviceChannelDescription = '盯盘服务运行期间显示的常驻通知';

/// Preference key (via [FlutterForegroundTask.saveData]) holding the latest
/// serialized [MonitorConfig] so the background isolate can rebuild it.
const String _configStorageKey = 'monitor_config';

/// Marker used when pushing a config update to the running task.
const String _configMessageType = 'monitor_config';

/// Marker used to request an immediate monitor cycle from the running task
/// (sent right after app launch so the first glance shows fresh data).
const String _checkNowMessageType = 'monitor_check_now';

/// `monitor_state` table keys holding the last quote snapshot and the
/// per-day alert cooldown table across service restarts.
const String _snapshotStateKey = 'quote_snapshot';
const String _tiersStateKey = 'alert_tiers';

/// Notification id of the foreground service itself (Android).
const int _serviceId = 1001;

/// Top-level callback registered with `flutter_foreground_task`.
///
/// It must stay a top-level function annotated with `@pragma('vm:entry-point')`
/// because it is invoked in the service's background isolate.
@pragma('vm:entry-point')
void stockMonitorTaskCallback() {
  FlutterForegroundTask.setTaskHandler(StockMonitorTaskHandler());
}

/// [TaskHandler] invoked by `flutter_foreground_task` inside the background
/// isolate. It forwards lifecycle callbacks to [BackgroundMonitorService].
class StockMonitorTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    await BackgroundMonitorService.ensureBackgroundInstance();
    final service = BackgroundMonitorService.instance;
    if (service != null) {
      // Run the first check immediately without blocking the plugin from
      // starting its repeat timer.
      unawaited(service.runMonitorCycle());
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    final service = BackgroundMonitorService.instance;
    if (service != null) {
      unawaited(service.runMonitorCycle());
    }
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    BackgroundMonitorService.instance?.resetRuntimeState();
  }

  @override
  void onReceiveData(Object data) {
    if (data is Map && data['type'] == _configMessageType) {
      BackgroundMonitorService.applyBackgroundConfig(
        BackgroundMonitorService.decodeMonitorConfig(data),
      );
    } else if (data is Map && data['type'] == _checkNowMessageType) {
      final service = BackgroundMonitorService.instance;
      if (service != null) {
        unawaited(service.runMonitorCycle());
      }
    }
  }
}

/// Runs the periodic intraday monitor inside a foreground service.
///
/// Dependencies are constructor-injected so `main()` can wire the service once
/// (Task 7) without any Riverpod dependency inside the background isolate:
///
/// ```dart
/// BackgroundMonitorService.instance = BackgroundMonitorService(
///   repository: portfolioRepository,
///   quoteClient: quoteClient,
///   evaluator: VolatilityEvaluator(),
///   notificationService: notificationService,
///   configProvider: () => currentConfig,
/// );
/// ```
///
/// When the task runs in a separate background isolate (Android/iOS start a
/// new Flutter engine for `TaskHandler`), the top-level [instance] is not
/// shared with the UI isolate. [StockMonitorTaskHandler.onStart] therefore
/// calls [ensureBackgroundInstance], which rebuilds the default dependency
/// graph from the persisted config and session storage in that isolate.
class BackgroundMonitorService {
  BackgroundMonitorService({
    required this.repository,
    required this.quoteClient,
    required this.evaluator,
    required this.notificationService,
    this.configProvider,
    this._subscriptionRepository,
    this._newsClient,
    this._marketClient,
    this._llmSettingsRepository,
    this._skillRepository,
    this._alertInsightService,
    this._simRepository,
    this._speechService,
    this.aiSimTrader,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final PortfolioRepository repository;
  final TencentQuoteClient quoteClient;
  final VolatilityEvaluator evaluator;
  final NotificationService notificationService;
  final MonitorConfig Function()? configProvider;
  final DateTime Function() _now;

  /// Optional dependencies for subscription push / auto review; lazily
  /// default-constructed so existing wiring stays untouched.
  SubscriptionRepository? _subscriptionRepository;
  MarketNewsClient? _newsClient;
  EastmoneyMarketClient? _marketClient;
  LlmSettingsRepository? _llmSettingsRepository;
  SkillRepository? _skillRepository;
  AlertInsightService? _alertInsightService;
  SimRepository? _simRepository;
  SpeechService? _speechService;
  AiSimTrader? aiSimTrader;

  SubscriptionRepository _subscriptionRepo() =>
      _subscriptionRepository ??= SubscriptionRepository();

  MarketNewsClient _news() => _newsClient ??= MarketNewsClient();

  EastmoneyMarketClient _market() => _marketClient ??= EastmoneyMarketClient();

  LlmSettingsRepository _llm() => _llmSettingsRepository ??= LlmSettingsRepository();

  SkillRepository _skills() => _skillRepository ??= SkillRepository(
        AppDatabase(),
      );

  AlertInsightService _insight() =>
      _alertInsightService ??= AlertInsightService();

  SimRepository _sim() => _simRepository ??= SimRepository(AppDatabase());

  SpeechService _speech() => _speechService ??= SpeechService();

  AiSimTrader _aiSim() =>
      aiSimTrader ??= AiSimTrader(
        repository: AiSimRepository(AppDatabase()),
        quoteClient: quoteClient,
        llmSettings: _llm(),
        settingsRepository: AiSimSettingsRepository(),
      );

  /// Shared service instance for the current isolate. Wire this once in
  /// `main()` (Task 7); the background isolate builds its own via
  /// [ensureBackgroundInstance].
  static BackgroundMonitorService? instance;

  /// Latest config passed to [startOrUpdateService]; used when no
  /// `configProvider` was injected.
  MonitorConfig _activeConfig = const MonitorConfig();

  /// Config loaded/pushed in the background isolate.
  static MonitorConfig? _backgroundConfig;

  /// Previous quote snapshot per full symbol, used for rapid-move detection.
  final Map<String, StockQuote> _previousQuotes = <String, StockQuote>{};

  /// Trading date (`yyyy-MM-dd`) that [_previousQuotes] belongs to; the map is
  /// cleared on a new trading day so overnight gaps are not treated as rapid
  /// moves.
  String? _snapshotTradingDate;

  bool _cycleInFlight = false;

  MonitorConfig get _currentConfig => configProvider?.call() ?? _activeConfig;

  /// Serializes [config] to a plain map (safe for `jsonEncode` and
  /// `sendDataToTask`).
  static Map<String, Object> encodeMonitorConfig(MonitorConfig config) =>
      <String, Object>{
        'intervalMinutes': config.intervalMinutes,
        'onlyTradingHours': config.onlyTradingHours,
        'rapidMoveThresholdPct': config.rapidMoveThresholdPct,
        'dailyMoveThresholdPct': config.dailyMoveThresholdPct,
        'takeProfitPct': config.takeProfitPct,
        'stopLossPct': config.stopLossPct,
      };

  /// Decodes a config from a JSON string or map produced by
  /// [encodeMonitorConfig]. Missing or invalid fields fall back to
  /// [MonitorConfig] defaults.
  static MonitorConfig decodeMonitorConfig(Object? raw) {
    Object? decoded = raw;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        decoded = null;
      }
    }
    if (decoded is! Map) {
      return const MonitorConfig();
    }
    final map = decoded;

    int readInt(String key, int fallback) {
      final value = map[key];
      if (value is int) {
        return value;
      }
      if (value is num && value.isFinite) {
        return value.toInt();
      }
      if (value is String) {
        return int.tryParse(value) ?? fallback;
      }
      return fallback;
    }

    double readDouble(String key, double fallback) {
      final value = map[key];
      if (value is num && value.isFinite) {
        return value.toDouble();
      }
      if (value is String) {
        final parsed = double.tryParse(value);
        if (parsed != null && parsed.isFinite) {
          return parsed;
        }
      }
      return fallback;
    }

    bool readBool(String key, bool fallback) {
      final value = map[key];
      return value is bool ? value : fallback;
    }

    const defaults = MonitorConfig();
    return MonitorConfig(
      intervalMinutes: readInt('intervalMinutes', defaults.intervalMinutes),
      onlyTradingHours: readBool('onlyTradingHours', defaults.onlyTradingHours),
      rapidMoveThresholdPct: readDouble(
        'rapidMoveThresholdPct',
        defaults.rapidMoveThresholdPct,
      ),
      dailyMoveThresholdPct: readDouble(
        'dailyMoveThresholdPct',
        defaults.dailyMoveThresholdPct,
      ),
      takeProfitPct: readDouble('takeProfitPct', defaults.takeProfitPct),
      stopLossPct: readDouble('stopLossPct', defaults.stopLossPct),
    );
  }

  /// Rebuilds [instance] inside the background isolate when the UI isolate's
  /// wiring is not available. No-op when [instance] is already set.
  ///
  /// Kept lightweight on purpose: the plugin only starts its repeat timer
  /// after [StockMonitorTaskHandler.onStart] completes, so nothing slow
  /// (notably no database access) may be awaited here. Persisted state is
  /// restored at the start of the first cycle instead.
  static Future<void> ensureBackgroundInstance() async {
    if (instance != null) {
      return;
    }
    // This isolate runs in the foreground-service engine, in the same
    // process as the UI engine. sqflite's single-instance registry is
    // process-wide, so opening the same path from both engines would alias
    // one native connection and break when either isolate closes it
    // (`database_closed`). Use a private connection for this isolate.
    AppDatabase.usePrivateConnection = true;

    MonitorConfig persisted = const MonitorConfig();
    try {
      final String? raw = await FlutterForegroundTask.getData<String>(
        key: _configStorageKey,
      );
      if (raw != null) {
        persisted = decodeMonitorConfig(raw);
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: failed to load persisted config: '
        '$error\n$stackTrace',
      );
    }
    _backgroundConfig = persisted;

    final notificationService = NotificationService();
    await notificationService.init();

    instance = BackgroundMonitorService(
      repository: PortfolioRepository(AppDatabase()),
      quoteClient: TencentQuoteClient(),
      evaluator: VolatilityEvaluator(),
      notificationService: notificationService,
      configProvider: () => _backgroundConfig ?? persisted,
    );
  }

  /// Applies a config pushed from the UI isolate via `sendDataToTask`.
  static void applyBackgroundConfig(MonitorConfig config) {
    _backgroundConfig = config;
  }

  /// Starts the foreground service, or updates it when already running.
  ///
  /// New config values are persisted for the background isolate, the repeat
  /// interval is updated through [FlutterForegroundTask.updateService], and
  /// the snapshot is pushed to the running task so its next cycle uses it.
  Future<void> startOrUpdateService(MonitorConfig config) async {
    _activeConfig = config;
    final taskOptions = _buildTaskOptions(config);
    final intervalMinutes = _effectiveIntervalMinutes(config);
    final nextCheck = _now().add(Duration(minutes: intervalMinutes));
    final notificationText = statusTextFor(config, _now(), nextCheck);

    FlutterForegroundTask.init(
      androidNotificationOptions: _androidNotificationOptions,
      iosNotificationOptions: _iosNotificationOptions,
      foregroundTaskOptions: taskOptions,
    );

    try {
      await _persistConfig(config);
      await _ensureNotificationPermission();

      if (await FlutterForegroundTask.isRunningService) {
        final updateResult = await FlutterForegroundTask.updateService(
          foregroundTaskOptions: taskOptions,
          notificationTitle: _notificationTitle,
          notificationText: notificationText,
          callback: stockMonitorTaskCallback,
        );
        if (updateResult is ServiceRequestFailure) {
          debugPrint(
            'BackgroundMonitorService: updateService failed: '
            '${updateResult.error}',
          );
        }
        FlutterForegroundTask.sendDataToTask(<String, Object>{
          'type': _configMessageType,
          ...encodeMonitorConfig(config),
        });
      } else {
        final startResult = await FlutterForegroundTask.startService(
          serviceId: _serviceId,
          serviceTypes: const <ForegroundServiceTypes>[
            ForegroundServiceTypes.dataSync,
          ],
          notificationTitle: _notificationTitle,
          notificationText: notificationText,
          notificationInitialRoute: '/',
          callback: stockMonitorTaskCallback,
        );
        if (startResult is ServiceRequestFailure) {
          debugPrint(
            'BackgroundMonitorService: startService failed: '
            '${startResult.error}',
          );
        }
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService.startOrUpdateService failed: '
        '$error\n$stackTrace',
      );
    }
  }

  /// Stops the foreground service and clears the in-memory quote snapshot.
  Future<void> stopService() async {
    resetRuntimeState();
    try {
      final result = await FlutterForegroundTask.stopService();
      if (result is ServiceRequestFailure) {
        debugPrint(
          'BackgroundMonitorService: stopService failed: ${result.error}',
        );
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService.stopService failed: $error\n$stackTrace',
      );
    }
  }

  /// Returns whether the foreground service is currently running.
  ///
  /// Returns `false` when the platform channel is unavailable.
  Future<bool> isRunning() async {
    try {
      return await FlutterForegroundTask.isRunningService;
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService.isRunning failed: $error\n$stackTrace',
      );
      return false;
    }
  }

  /// Clears the in-memory previous-quote snapshot.
  void resetRuntimeState() {
    _previousQuotes.clear();
    _snapshotTradingDate = null;
  }

  /// Asks the running background task to run a monitor cycle immediately.
  ///
  /// Sent right after app launch so the user's first glance at the app
  /// reflects a fresh check even when the next repeat tick is minutes away.
  /// Harmless when the task just started: its `onStart` cycle is already in
  /// flight and overlapping cycles are skipped.
  static void sendCheckNow() {
    try {
      FlutterForegroundTask.sendDataToTask(<String, Object>{
        'type': _checkNowMessageType,
      });
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService.sendCheckNow failed: $error\n$stackTrace',
      );
    }
  }

  /// Whether the persisted snapshot + cooldown table has been loaded into
  /// this instance. Attempted once at the start of the first cycle.
  bool _persistedStateRestored = false;

  /// Restores persisted state once before the first cycle evaluates alerts.
  Future<void> _ensurePersistedStateRestored() async {
    if (_persistedStateRestored) {
      return;
    }
    await restorePersistedState();
  }

  /// Restores the persisted quote snapshot and alert cooldown table into
  /// this instance.
  ///
  /// Runs at the start of the first cycle in a fresh background isolate
  /// (service restarts are common on OEM ROMs) so rapid-move detection keeps
  /// its baseline and alerts already emitted today are not re-fired. The
  /// snapshot's trading date is kept as-is; the next cycle clears it when it
  /// belongs to a different day, so overnight gaps are still not treated as
  /// rapid moves.
  @visibleForTesting
  Future<void> restorePersistedState() async {
    _persistedStateRestored = true;
    try {
      final rawSnapshot = await repository.loadMonitorState(_snapshotStateKey);
      if (rawSnapshot != null) {
        final decoded = jsonDecode(rawSnapshot);
        if (decoded is Map) {
          final date = decoded['date'];
          if (date is String) {
            _snapshotTradingDate = date;
          }
          final prices = decoded['prices'];
          if (prices is Map) {
            _previousQuotes.clear();
            for (final entry in prices.entries) {
              final symbol = entry.key;
              final price = entry.value;
              if (symbol is String &&
                  price is num &&
                  price.isFinite &&
                  price > 0) {
                _previousQuotes[symbol] = _snapshotQuote(symbol, price.toDouble());
              }
            }
          }
        }
      }

      final rawTiers = await repository.loadMonitorState(_tiersStateKey);
      if (rawTiers != null) {
        final decoded = jsonDecode(rawTiers);
        if (decoded is Map) {
          final tiers = <String, int>{};
          for (final entry in decoded.entries) {
            final key = entry.key;
            final tier = entry.value;
            if (key is String && tier is num) {
              tiers[key] = tier.toInt();
            }
          }
          evaluator.restoreHighestTierByKey(tiers);
        }
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: restore persisted state failed: '
        '$error\n$stackTrace',
      );
    }
  }

  /// Persists the previous-quote snapshot and the alert cooldown table so a
  /// restarted background isolate can continue where this one left off.
  Future<void> _persistRuntimeState(String tradingDate) async {
    try {
      await repository.saveMonitorState(
        _snapshotStateKey,
        jsonEncode(<String, Object>{
          'date': tradingDate,
          'prices': <String, double>{
            for (final entry in _previousQuotes.entries)
              entry.key: entry.value.currentPrice,
          },
        }),
      );
      await repository.saveMonitorState(
        _tiersStateKey,
        jsonEncode(evaluator.highestTierByKeySnapshot),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: persist runtime state failed: '
        '$error\n$stackTrace',
      );
    }
  }

  /// Minimal [StockQuote] holding only the last seen price; evaluation only
  /// reads `currentPrice` from previous snapshot quotes.
  static StockQuote _snapshotQuote(String fullSymbol, double price) {
    final code =
        fullSymbol.length > 2 ? fullSymbol.substring(2) : fullSymbol;
    return StockQuote(
      fullSymbol: fullSymbol,
      code: code,
      name: '',
      currentPrice: price,
      prevClose: price,
      openPrice: price,
      highPrice: price,
      lowPrice: price,
      changePercent: 0,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  /// Runs one monitoring cycle. Never throws; overlapping calls are skipped.
  Future<void> runMonitorCycle() async {
    if (_cycleInFlight) {
      return;
    }
    _cycleInFlight = true;
    try {
      await _runMonitorCycle();
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: monitor cycle failed: '
        '$error\n$stackTrace',
      );
    } finally {
      _cycleInFlight = false;
      // Refresh the countdown even when the cycle failed (network error,
      // database hiccup, ...): the notification must never stay frozen on a
      // stale "next check" time.
      await _refreshCountdownNotification();
    }
  }

  /// Rewrites the persistent notification with the next-check time derived
  /// from the current clock, the configured interval and trading-hours mode.
  Future<void> _refreshCountdownNotification() async {
    try {
      final config = _currentConfig;
      final now = _now();
      final nextCheck = now.add(
        Duration(minutes: _effectiveIntervalMinutes(config)),
      );
      await _updateNotification(statusTextFor(config, now, nextCheck));
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: refresh notification failed: '
        '$error\n$stackTrace',
      );
    }
  }

  Future<void> _runMonitorCycle() async {
    final config = _currentConfig;
    final now = _now();

    // Load the persisted snapshot + cooldown table once, before the first
    // evaluation (kept out of onStart so the plugin's repeat timer starts
    // immediately).
    await _ensurePersistedStateRestored();

    // Announcement/research subscriptions and the daily auto review run even
    // outside trading hours (announcements publish in the evening and the
    // review time is typically after the close). Both are internally
    // throttled, so off-hours cycles stay cheap.
    unawaited(_runBackgroundChecks(now));

    if (config.onlyTradingHours && !TradingHoursChecker.isTradingTime(now)) {
      // Outside trading hours: skip all quote requests. The countdown
      // notification is refreshed in runMonitorCycle's finally block.
      return;
    }

    final holdings = await repository.getAllHoldings();
    final tradingDate = _formatTradingDate(now);
    if (holdings.isNotEmpty) {
      final symbols = <String>[
        for (final holding in holdings) holding.fullSymbol,
      ];
      final quotes = await quoteClient.fetchBatchQuotes(symbols);

      if (_snapshotTradingDate != tradingDate) {
        _previousQuotes.clear();
        _snapshotTradingDate = tradingDate;
      }

      for (final holding in holdings) {
        final currentQuote = quotes[holding.fullSymbol];
        if (currentQuote == null) {
          continue;
        }
        final previousQuote = _previousQuotes[holding.fullSymbol];
        final alerts = evaluator.evaluate(
          holding: holding,
          currentQuote: currentQuote,
          previousSnapshotQuote: previousQuote,
          config: config,
          tradingDate: tradingDate,
        );
        _previousQuotes[holding.fullSymbol] = currentQuote;

        for (final alert in alerts) {
          await _dispatchAlert(alert, tradingDate);
        }
      }
    }

    // Persist the snapshot + cooldown table so a restarted background isolate
    // keeps its rapid-move baseline and does not re-fire today's alerts.
    await _persistRuntimeState(tradingDate);
  }

  /// Notification text for a cycle: when the next check lands outside a
  /// trading session (only-trading-hours mode), the market is already closed
  /// by then, so the notification switches to the off-hours text immediately
  /// instead of promising a next check.
  @visibleForTesting
  static String statusTextFor(
    MonitorConfig config,
    DateTime now,
    DateTime nextCheck,
  ) {
    final nextIsTrading = !config.onlyTradingHours ||
        TradingHoursChecker.isTradingTime(nextCheck);
    return nextIsTrading
        ? '正在盯盘：下次检查 ${_formatHhMm(nextCheck)}'
        : _offHoursNotificationText;
  }

  // -------------------------------------------------------------------------
  // Subscription push & daily auto review
  // -------------------------------------------------------------------------

  /// Cooldown between subscription checks (announcements / research).
  static const Duration _subscriptionCheckCooldown = Duration(minutes: 60);

  /// Max notifications per subscription check.
  static const int _maxAnnounceNotifications = 5;
  static const int _maxResearchNotifications = 3;

  DateTime? _lastSubscriptionCheckAt;
  bool _autoReviewInFlight = false;
  bool _subscriptionCheckInFlight = false;

  /// Snapshot cooldown for the paper-trading equity curve.
  static const Duration _simSnapshotCooldown = Duration(hours: 1);
  DateTime? _lastSimSnapshotAt;

  Future<void> _runBackgroundChecks(DateTime now) async {
    await _checkAutoReview(now);
    await _checkSubscriptions(now);
    await _checkSimSnapshot(now);
    await _runAiSim(now);
  }

  /// Lets the AI manage the paper-trading account once per polling cycle.
  ///
  /// Runs only during A-share trading sessions; the feature switch, API key
  /// check and the minimum-decision-gap guard live inside [AiSimTrader], so
  /// this is a cheap no-op whenever the feature is disabled. Failures are
  /// only logged and never block alerts or the poll cycle.
  Future<void> _runAiSim(DateTime now) async {
    if (!TradingHoursChecker.isTradingTime(now)) {
      return;
    }
    try {
      final result = await _aiSim().runCycle(at: now);
      if (result.status == AiSimCycleStatus.failed) {
        debugPrint('BackgroundMonitorService: AI sim cycle: ${result.message}');
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: AI sim cycle failed: '
        '$error\n$stackTrace',
      );
    }
  }

  /// Upserts today's paper-trading equity snapshot (throttled to once per
  /// hour) so the equity curve grows while the app is not opened.
  Future<void> _checkSimSnapshot(DateTime now) async {
    final last = _lastSimSnapshotAt;
    if (last != null && now.difference(last) < _simSnapshotCooldown) {
      return;
    }
    _lastSimSnapshotAt = now;
    try {
      final simRepository = _sim();
      final positions = await simRepository.getPositions();
      if (positions.isEmpty) {
        return;
      }
      final account = await simRepository.getOrCreateAccount();
      final quotes = await quoteClient.fetchBatchQuotes(<String>[
        for (final position in positions) position.fullSymbol,
      ]);
      var positionValue = 0.0;
      for (final position in positions) {
        final quote = quotes[position.fullSymbol];
        final price = quote?.currentPrice ?? position.avgCost;
        if (price > 0) {
          positionValue += price * position.quantity;
        }
      }
      await simRepository.upsertSnapshot(
        SimSnapshot(
          date: SimEngine.formatDate(now),
          totalAsset: account.cash + positionValue,
          cash: account.cash,
          positionValue: positionValue,
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('BackgroundMonitorService: sim snapshot failed: '
          '$error\n$stackTrace');
    }
  }

  /// Runs the daily AI review once per trading day after the scheduled time.
  ///
  /// Silent no-ops: disabled, already ran today, weekend, no API key, no
  /// holdings, or a failed LLM call (failures only logged, never notified).
  Future<void> _checkAutoReview(DateTime now) async {
    if (_autoReviewInFlight) {
      return;
    }
    final subscriptionRepo = _subscriptionRepo();
    final enabled = await subscriptionRepo.isAutoReviewEnabled();
    final scheduledTime = await subscriptionRepo.getAutoReviewTime();
    final lastRunDate = await subscriptionRepo.getLastAutoReviewDate();
    if (!AutoReviewScheduler.shouldRun(
      now: now,
      enabled: enabled,
      scheduledTime: scheduledTime,
      lastRunDate: lastRunDate,
    )) {
      return;
    }

    _autoReviewInFlight = true;
    try {
      final llmRepo = _llm();
      final provider = await llmRepo.getActiveProviderConfig();
      final apiKey = await llmRepo.getApiKey(provider.id);
      if (apiKey == null ||
          apiKey.trim().isEmpty ||
          provider.baseUrl.trim().isEmpty) {
        return; // Not configured yet; don't notify, try again tomorrow.
      }
      final holdings = await repository.getAllHoldings();
      if (holdings.isEmpty) {
        return;
      }

      final symbols = <String>[
        for (final holding in holdings) holding.fullSymbol,
      ];
      final quotes = await quoteClient.fetchBatchQuotes(symbols);
      final klineResults = await Future.wait<MapEntry<String, KlineSummary?>>(
        holdings.map((holding) async {
          final summary = await quoteClient.fetch30DayKlineSummary(
            holding.fullSymbol,
          );
          return MapEntry<String, KlineSummary?>(holding.fullSymbol, summary);
        }),
      );
      final klines = <String, KlineSummary>{
        for (final entry in klineResults)
          if (entry.value != null) entry.key: entry.value!,
      };
      final latestNews = await _news().fetchLatestNews(holdings);

      String analysisFramework = '';
      final skillRepo = _skills();
      final frameworkOverride = await skillRepo.getFrameworkOverride();
      final activeSkillId = await skillRepo.getActiveSkillId();
      final activeSkill = activeSkillId.isEmpty
          ? null
          : await skillRepo.getSkillById(activeSkillId);
      analysisFramework = composeAnalysisSystemPrompt(
        framework: frameworkOverride.isEmpty
            ? defaultAnalysisFramework
            : frameworkOverride,
        skill: activeSkill,
      );

      final report = await OpenAiCompatibleClient().runDailyDiagnosis(
        provider: provider,
        apiKey: apiKey.trim(),
        holdings: holdings,
        quotes: quotes,
        klines: klines,
        latestNews: latestNews,
        analysisFramework: analysisFramework,
      );
      if (report.riskScore < 0) {
        return; // Degraded report; nothing useful to save.
      }

      await repository.insertAiReport(
        reportDate: AutoReviewScheduler.formatDate(report.generatedAt),
        modelUsed: report.modelUsed,
        riskLevel: report.riskLevel,
        riskScore: report.riskScore,
        content: encodeDiagnosisReportContent(report),
        generatedAt: report.generatedAt,
      );
      await notificationService.showInfoNotification(
        id: 2001,
        title: '灵犀盘每日复盘已生成',
        body: '风险等级:${report.riskLevel}(${report.riskScore} 分) · '
            '${_truncate(report.portfolioSummary, 100)}',
      );
    } catch (error, stackTrace) {
      debugPrint('BackgroundMonitorService: auto review failed: '
          '$error\n$stackTrace');
    } finally {
      // Mark the attempt so a failing configuration doesn't retry every
      // polling cycle for the rest of the day.
      try {
        await _subscriptionRepo().setLastAutoReviewDate(
          AutoReviewScheduler.formatDate(now),
        );
      } catch (_) {
        // Ignore storage failures.
      }
      _autoReviewInFlight = false;
    }
  }

  /// Checks for new announcements / research reports of held stocks and
  /// pushes notifications. Throttled to once per 60 minutes.
  Future<void> _checkSubscriptions(DateTime now) async {
    if (_subscriptionCheckInFlight) {
      return;
    }
    final lastCheck = _lastSubscriptionCheckAt;
    if (lastCheck != null &&
        now.difference(lastCheck) < _subscriptionCheckCooldown) {
      return;
    }
    final subscriptionRepo = _subscriptionRepo();
    final announceEnabled = await subscriptionRepo.isAnnounceNotifyEnabled();
    final researchEnabled = await subscriptionRepo.isResearchNotifyEnabled();
    if (!announceEnabled && !researchEnabled) {
      return;
    }
    _subscriptionCheckInFlight = true;
    _lastSubscriptionCheckAt = now;
    try {
      final holdings = await repository.getAllHoldings();
      if (holdings.isEmpty) {
        return;
      }
      if (announceEnabled) {
        await _checkAnnouncements(subscriptionRepo, holdings);
      }
      if (researchEnabled) {
        await _checkResearch(subscriptionRepo, holdings);
      }
    } catch (error, stackTrace) {
      debugPrint('BackgroundMonitorService: subscription check failed: '
          '$error\n$stackTrace');
    } finally {
      _subscriptionCheckInFlight = false;
    }
  }

  Future<void> _checkAnnouncements(
    SubscriptionRepository subscriptionRepo,
    List<Holding> holdings,
  ) async {
    final cursor = await subscriptionRepo.getAnnounceCursor();
    var notified = 0;
    for (final holding in holdings) {
      final code = holding.code;
      final items = await _news().fetchAnnouncementsForCode(code);
      if (items.isEmpty) {
        continue;
      }
      String maxDate = items.first.noticeDate;
      for (final item in items) {
        if (item.noticeDate.compareTo(maxDate) > 0) {
          maxDate = item.noticeDate;
        }
      }
      final lastSeen = cursor[code];
      if (lastSeen == null) {
        // First check for this stock: baseline silently, no notification.
        cursor[code] = maxDate;
        continue;
      }
      if (maxDate.compareTo(lastSeen) <= 0) {
        continue;
      }
      cursor[code] = maxDate;
      final fresh = items
          .where(
            (item) =>
                item.noticeDate.isNotEmpty &&
                item.noticeDate.compareTo(lastSeen) > 0,
          )
          .toList();
      for (final item in fresh.take(2)) {
        if (notified >= _maxAnnounceNotifications) {
          break;
        }
        notified++;
        await notificationService.showInfoNotification(
          id: 2100 + notified,
          title: '📢 ${holding.name}($code) 新公告',
          body: item.title,
        );
      }
      if (notified >= _maxAnnounceNotifications) {
        break;
      }
    }
    await subscriptionRepo.setAnnounceCursor(cursor);
  }

  Future<void> _checkResearch(
    SubscriptionRepository subscriptionRepo,
    List<Holding> holdings,
  ) async {
    final cursor = await subscriptionRepo.getResearchCursor();
    final begin = DateTime.now().subtract(const Duration(days: 30));
    final beginTime =
        '${begin.year}-${begin.month.toString().padLeft(2, '0')}-'
        '${begin.day.toString().padLeft(2, '0')}';
    var notified = 0;
    for (final holding in holdings) {
      final code = holding.code;
      final reports = await _market().fetchResearchReports(
        code: code,
        beginTime: beginTime,
        pageSize: 5,
      );
      if (reports.isEmpty) {
        continue;
      }
      String maxDate = reports.first.publishDate;
      for (final report in reports) {
        if (report.publishDate.compareTo(maxDate) > 0) {
          maxDate = report.publishDate;
        }
      }
      final lastSeen = cursor[code];
      if (lastSeen == null) {
        cursor[code] = maxDate;
        continue;
      }
      if (maxDate.compareTo(lastSeen) <= 0) {
        continue;
      }
      cursor[code] = maxDate;
      final fresh = reports
          .where(
            (report) =>
                report.publishDate.isNotEmpty &&
                report.publishDate.compareTo(lastSeen) > 0,
          )
          .toList();
      for (final report in fresh.take(2)) {
        if (notified >= _maxResearchNotifications) {
          break;
        }
        notified++;
        await notificationService.showInfoNotification(
          id: 2200 + notified,
          title: '📊 ${holding.name}($code) 新研报 · ${report.ratingName}',
          body: '${report.title}\n${report.orgName}'
              '${report.researcher.isEmpty ? '' : ' · ${report.researcher}'}',
        );
      }
      if (notified >= _maxResearchNotifications) {
        break;
      }
    }
    await subscriptionRepo.setResearchCursor(cursor);
  }

  static String _truncate(String text, int maxLength) {
    if (text.length <= maxLength) {
      return text;
    }
    return '${text.substring(0, maxLength)}…';
  }

  Future<void> _dispatchAlert(AlertEvent alert, String tradingDate) async {
    try {
      await notificationService.showStockAlert(alert);
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: showStockAlert failed: '
        '$error\n$stackTrace',
      );
    }
    try {
      await repository.insertAlertLog(
        tradingDate: tradingDate,
        fullSymbol: alert.fullSymbol,
        name: alert.name,
        alertType: alert.type.name,
        tier: alert.tier,
        message: alert.message,
        createdAt: alert.createdAt,
      );
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: insertAlertLog failed: '
        '$error\n$stackTrace',
      );
    }

    // Rapid moves (急涨/急跌) optionally get a follow-up AI insight
    // notification. Runs unawaited so the alert itself is never delayed.
    if (alert.type == AlertType.rapidSurge || alert.type == AlertType.rapidDrop) {
      unawaited(_maybeSendAiInsight(alert));
    }

    // Optional voice announcement of the alert (system TTS).
    unawaited(_maybeSpeakAlert(alert));
  }

  /// Reads the alert aloud when 语音播报预警 is enabled. Best-effort: TTS
  /// failures are silent no-ops.
  Future<void> _maybeSpeakAlert(AlertEvent alert) async {
    try {
      final enabled = await _subscriptionRepo().isAlertSpeechEnabled();
      if (!enabled) {
        return;
      }
      final label =
          NotificationService.alertTypeLabels[alert.type] ?? alert.type.name;
      await _speech().speak('${alert.name},$label。${alert.message}');
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: speech failed: $error\n$stackTrace',
      );
    }
  }

  /// Follow-up notification explaining a rapid move with AI. Skipped when the
  /// feature is disabled, no API key is set, or the stock is cooling down.
  Future<void> _maybeSendAiInsight(AlertEvent alert) async {
    try {
      final subscriptionRepo = _subscriptionRepo();
      final enabled = await subscriptionRepo.isAlertAiInsightEnabled();
      if (!enabled) {
        return;
      }
      final code = NotificationService.extractCode(alert.fullSymbol);
      final insightService = _insight();
      if (insightService.isCoolingDown(code)) {
        return;
      }
      final llmRepo = _llm();
      final provider = await llmRepo.getActiveProviderConfig();
      final apiKey = await llmRepo.getApiKey(provider.id);
      if (apiKey == null ||
          apiKey.trim().isEmpty ||
          provider.baseUrl.trim().isEmpty) {
        return;
      }
      final insight = await insightService.generate(
        provider: provider,
        apiKey: apiKey.trim(),
        name: alert.name,
        code: code,
        alertMessage: alert.message,
      );
      if (insight == null) {
        return;
      }
      await notificationService.showInfoNotification(
        id: 3000 + (_stableHash(code) % 1000),
        title: '🤖 AI 异动解读 · ${alert.name}($code)',
        body: '$insight\n\n${alert.message}',
      );
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: AI insight failed: $error\n$stackTrace',
      );
    }
  }

  /// Small deterministic hash so each stock's insight notification reuses one
  /// stable id (new insights overwrite the previous one in the shade).
  static int _stableHash(String text) {
    var hash = 0;
    for (final rune in text.runes) {
      hash = (hash * 31 + rune) & 0x7fffffff;
    }
    return hash;
  }

  Future<void> _updateNotification(String text) async {
    try {
      final result = await FlutterForegroundTask.updateService(
        notificationTitle: _notificationTitle,
        notificationText: text,
      );
      if (result is ServiceRequestFailure) {
        debugPrint(
          'BackgroundMonitorService: updateService failed: ${result.error}',
        );
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: updateService threw: $error\n$stackTrace',
      );
    }
  }

  Future<void> _persistConfig(MonitorConfig config) async {
    try {
      await FlutterForegroundTask.saveData(
        key: _configStorageKey,
        value: jsonEncode(encodeMonitorConfig(config)),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: failed to persist config: '
        '$error\n$stackTrace',
      );
    }
  }

  Future<void> _ensureNotificationPermission() async {
    try {
      final permission =
          await FlutterForegroundTask.checkNotificationPermission();
      if (permission != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
    } catch (error, stackTrace) {
      debugPrint(
        'BackgroundMonitorService: notification permission check failed: '
        '$error\n$stackTrace',
      );
    }
  }

  static final AndroidNotificationOptions _androidNotificationOptions =
      AndroidNotificationOptions(
        channelId: _serviceChannelId,
        channelName: _serviceChannelName,
        channelDescription: _serviceChannelDescription,
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        enableVibration: false,
        playSound: false,
        showWhen: false,
        onlyAlertOnce: true,
      );

  static const IOSNotificationOptions _iosNotificationOptions =
      IOSNotificationOptions(showNotification: true, playSound: false);

  static ForegroundTaskOptions _buildTaskOptions(MonitorConfig config) {
    final minutes = _effectiveIntervalMinutes(config);
    return ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.repeat(minutes * 60 * 1000),
      autoRunOnBoot: true,
      autoRunOnMyPackageReplaced: true,
      allowWakeLock: true,
      allowWifiLock: true,
      allowAutoRestart: true,
      stopWithTask: false,
    );
  }

  static int _effectiveIntervalMinutes(MonitorConfig config) =>
      config.intervalMinutes < 1 ? 1 : config.intervalMinutes;

  static String _formatTradingDate(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  static String _formatHhMm(DateTime date) {
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }
}
