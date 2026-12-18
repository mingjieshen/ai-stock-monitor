import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/constants/llm_presets.dart';
import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/llm_settings_repository.dart';
import 'package:ai_stock_monitor/features/ai_advisor/domain/llm_provider_config.dart';
import 'package:ai_stock_monitor/features/ai_advisor/presentation/settings_screen.dart';
import 'package:ai_stock_monitor/features/monitor/data/monitor_config_repository.dart';
import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/portfolio/presentation/portfolio_screen.dart';
import 'package:ai_stock_monitor/main.dart';

/// In-memory [LlmSettingsRepository] so the widget tests never touch the
/// `flutter_secure_storage` platform channel.
class _InMemoryLlmSettingsRepository extends LlmSettingsRepository {
  LlmProviderId activeProviderId = LlmProviderId.deepseek;
  final Map<LlmProviderId, String> apiKeys = <LlmProviderId, String>{};
  String customBaseUrl = '';
  String customModelName = '';

  @override
  Future<LlmProviderId> getActiveProviderId() async => activeProviderId;

  @override
  Future<void> setActiveProviderId(LlmProviderId id) async {
    activeProviderId = id;
  }

  @override
  Future<String?> getApiKey(LlmProviderId id) async => apiKeys[id];

  @override
  Future<void> setApiKey(LlmProviderId id, String apiKey) async {
    apiKeys[id] = apiKey;
  }

  @override
  Future<String> getCustomBaseUrl() async => customBaseUrl;

  @override
  Future<void> setCustomBaseUrl(String baseUrl) async {
    customBaseUrl = baseUrl;
  }

  @override
  Future<String> getCustomModelName() async => customModelName;

  @override
  Future<void> setCustomModelName(String modelName) async {
    customModelName = modelName;
  }

  @override
  Future<LlmProviderConfig> getActiveProviderConfig() async {
    final preset = llmPresetById(activeProviderId);
    if (activeProviderId != LlmProviderId.custom) {
      return preset;
    }
    return preset.copyWith(
      baseUrl: customBaseUrl,
      modelName: customModelName,
      availableModels: customModelName.isEmpty
          ? const <String>[]
          : <String>[customModelName],
    );
  }
}

/// In-memory [MonitorConfigRepository] so the widget tests never touch the
/// `shared_preferences` platform channel.
class _InMemoryMonitorConfigRepository extends MonitorConfigRepository {
  MonitorConfig config = const MonitorConfig();

  @override
  Future<MonitorConfig> loadConfig() async => config;

  @override
  Future<void> saveConfig(MonitorConfig config) async {
    this.config = config;
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late _InMemoryLlmSettingsRepository llmSettings;
  late _InMemoryMonitorConfigRepository monitorConfig;

  setUp(() {
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    llmSettings = _InMemoryLlmSettingsRepository();
    monitorConfig = _InMemoryMonitorConfigRepository();
  });

  tearDown(() async {
    await appDatabase.close();
  });

  /// Pumps the app root widget (never calls `main()`) with platform-channel
  /// dependent repositories replaced by in-memory implementations.
  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(appDatabase),
          llmSettingsRepositoryProvider.overrideWithValue(llmSettings),
          monitorConfigRepositoryProvider.overrideWithValue(monitorConfig),
        ],
        child: const AiStockMonitorApp(),
      ),
    );
    // Advance async providers (DB / settings repositories) without
    // `pumpAndSettle`, which can spin forever on loading indicators.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('bottom navigation exposes 持仓盯盘 / AI诊断 / 设置 tabs', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final navBarFinder = find.byType(NavigationBar);
    expect(navBarFinder, findsOneWidget);

    final navBar = tester.widget<NavigationBar>(navBarFinder);
    final labels = navBar.destinations
        .cast<NavigationDestination>()
        .map((destination) => destination.label)
        .toList();
    expect(labels, <String>['持仓盯盘', 'AI诊断', '设置']);

    expect(
      find.descendant(of: navBarFinder, matching: find.text('持仓盯盘')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: navBarFinder, matching: find.text('AI诊断')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: navBarFinder, matching: find.text('设置')),
      findsOneWidget,
    );
  });

  testWidgets(
    'switching to 设置 shows monitor interval and LLM provider options',
    (WidgetTester tester) async {
      await pumpApp(tester);

      // Settings tab content is offstage before switching.
      expect(find.text('5分钟'), findsNothing);

      final navBar = find.byType(NavigationBar);
      await tester.tap(find.descendant(of: navBar, matching: find.text('设置')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Monitor polling interval options.
      expect(find.text('5分钟'), findsOneWidget);
      expect(find.text('15分钟'), findsOneWidget);
      expect(find.text('30分钟'), findsOneWidget);
      expect(find.text('60分钟'), findsOneWidget);

      // LLM provider choices (scroll into the viewport first).
      await tester.ensureVisible(find.text('DeepSeek'));
      await tester.pump();
      expect(find.text('DeepSeek'), findsOneWidget);
      expect(find.text('通义千问'), findsOneWidget);
      expect(find.text('Kimi'), findsOneWidget);
      expect(find.text('自定义'), findsOneWidget);

      // Switching provider persists the active provider.
      await tester.ensureVisible(find.text('通义千问'));
      await tester.pump();
      await tester.tap(find.text('通义千问'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(llmSettings.activeProviderId, LlmProviderId.qwen);

      // Switching interval persists to the monitor config repository.
      await tester.ensureVisible(find.text('30分钟'));
      await tester.pump();
      await tester.tap(find.text('30分钟'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(monitorConfig.config.intervalMinutes, 30);
    },
  );
}
