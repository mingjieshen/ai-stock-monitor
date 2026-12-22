import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/constants/llm_presets.dart';
import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/ai_advisor/data/llm_settings_repository.dart';
import 'package:ai_stock_monitor/features/ai_advisor/domain/llm_provider_config.dart';
import 'package:ai_stock_monitor/features/ai_advisor/presentation/settings_screen.dart';
import 'package:ai_stock_monitor/features/monitor/data/monitor_config_repository.dart';
import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/monitor/presentation/monitor_config_provider.dart';
import 'package:ai_stock_monitor/features/portfolio/presentation/portfolio_screen.dart';
import 'package:ai_stock_monitor/features/settings/data/font_scale_repository.dart';
import 'package:ai_stock_monitor/features/settings/presentation/font_scale_provider.dart';
import 'package:ai_stock_monitor/features/sim_trading/data/sim_repository.dart';
import 'package:ai_stock_monitor/features/sim_trading/presentation/ai_sim_screen.dart';
import 'package:ai_stock_monitor/features/sim_trading/presentation/sim_trading_screen.dart';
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

/// In-memory [FontScaleRepository] for the same reason.
class _InMemoryFontScaleRepository extends FontScaleRepository {
  double scale = FontScaleRepository.defaultScale;

  @override
  Future<double> loadScale() async => scale;

  @override
  Future<void> saveScale(double scale) async {
    this.scale = scale;
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    // `testWidgets` runs in FakeAsync, where the isolate-based ffi factory's
    // DB futures never complete (they hang as pending futures instead). That
    // keeps network clients from ever starting inside widget tests — a
    // Dio request would deadlock the fake event loop. DB behaviour itself is
    // covered by the repository tests, which run in real async.
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late _InMemoryLlmSettingsRepository llmSettings;
  late _InMemoryMonitorConfigRepository monitorConfig;
  late _InMemoryFontScaleRepository fontScale;

  setUp(() {
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    llmSettings = _InMemoryLlmSettingsRepository();
    monitorConfig = _InMemoryMonitorConfigRepository();
    fontScale = _InMemoryFontScaleRepository();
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
          fontScaleRepositoryProvider.overrideWithValue(fontScale),
          simRepositoryProvider.overrideWithValue(
            SimRepository(appDatabase),
          ),
        ],
        child: const AiStockMonitorApp(),
      ),
    );
    // Advance async providers (DB / settings repositories) without
    // `pumpAndSettle`, which can spin forever on loading indicators.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets(
    'bottom navigation exposes 持仓盯盘 / AI诊断 / 市场 / 模拟盘 / 技能 / 设置 tabs',
    (WidgetTester tester) async {
      await pumpApp(tester);

      final navBarFinder = find.byType(NavigationBar);
      expect(navBarFinder, findsOneWidget);

      final navBar = tester.widget<NavigationBar>(navBarFinder);
      final labels = navBar.destinations
          .cast<NavigationDestination>()
          .map((destination) => destination.label)
          .toList();
      expect(
        labels,
        <String>['持仓盯盘', 'AI诊断', '市场', '模拟盘', '技能', '设置'],
      );

      for (final label in <String>[
        '持仓盯盘',
        'AI诊断',
        '市场',
        '模拟盘',
        '技能',
        '设置',
      ]) {
        expect(
          find.descendant(of: navBarFinder, matching: find.text(label)),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets('switching to 模拟盘 shows the loading state', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    // The sim screen is not constructed before its tab is opened.
    expect(find.text('模拟盘 · 实盘对战'), findsNothing);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('模拟盘')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // DB futures stay pending under FakeAsync, so the screen keeps its
    // loading state; the static AppBar title proves it was constructed.
    expect(find.text('模拟盘 · 实盘对战'), findsOneWidget);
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

      // Expand 监控设置, then check the polling interval options.
      await tester.tap(find.byKey(const ValueKey<String>('section-monitor')));
      await tester.pump();
      expect(find.text('5分钟'), findsOneWidget);
      expect(find.text('15分钟'), findsOneWidget);
      expect(find.text('30分钟'), findsOneWidget);
      expect(find.text('60分钟'), findsOneWidget);

      // Switching interval persists to the monitor config repository.
      await tester.ensureVisible(find.text('30分钟'));
      await tester.pump();
      await tester.tap(find.text('30分钟'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(monitorConfig.config.intervalMinutes, 30);

      // Expand the LLM section, then check provider choices.
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('section-llm')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('section-llm')));
      await tester.pump();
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
    },
  );

  testWidgets('settings sections are collapsed by default and expand on tap', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('设置')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // All section titles visible; contents hidden until expanded.
    expect(find.text('监控设置'), findsOneWidget);
    expect(find.text('大模型配置（BYOK）'), findsOneWidget);
    expect(find.text('订阅与推送'), findsOneWidget);
    expect(find.text('配置迁移'), findsOneWidget);
    expect(find.text('工具'), findsOneWidget);
    expect(find.text('5分钟'), findsNothing);
    expect(find.text('API Key'), findsNothing);
    expect(find.text('持仓公告推送'), findsNothing);

    // Tapping a section header reveals its content.
    await tester.tap(find.byKey(const ValueKey<String>('section-monitor')));
    await tester.pump();
    expect(find.text('5分钟'), findsOneWidget);
  });

  testWidgets('font scale chips apply the chosen size immediately app-wide', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('设置')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byKey(const ValueKey<String>('section-display')));
    await tester.pump();
    expect(find.text('字体大小'), findsOneWidget);

    // Default chip selected; no persisted change yet.
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey<String>('font-scale-1.00')),
          )
          .selected,
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey<String>('font-scale-1.15')));
    await tester.pump();

    // Persisted through the repository and applied via the app-level
    // MaterialApp builder: the settings AppBar title now renders at 1.15x.
    expect(fontScale.scale, 1.15);
    final appBarTitle = tester.element(
      find.descendant(of: find.byType(AppBar), matching: find.text('设置')),
    );
    expect(
      MediaQuery.textScalerOf(appBarTitle).scale(10),
      closeTo(11.5, 0.01),
    );
  });

  testWidgets('switching to 技能 renders the skill marketplace sections', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('技能')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // Static sections render (built-in skill seeding is covered by
    // skill_repository_test, which runs with real async).
    expect(find.text('已安装技能'), findsOneWidget);
    expect(find.text('在线技能市场'), findsOneWidget);
    expect(find.text('AI 分析框架'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('用已安装技能优化分析框架'), findsOneWidget);
  });

  testWidgets('import dialog does not overflow when the keyboard is open', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('设置')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 配置迁移 is collapsed by default; expand it first.
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('section-transfer')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('section-transfer')));
    await tester.pump();
    await tester.ensureVisible(find.text('导入持仓'));
    await tester.pump();
    await tester.tap(find.text('导入持仓'));
    await tester.pump();

    // Simulate the on-screen keyboard squeezing the available height, plus a
    // large system font scale (the combination that produced the
    // "BOTTOM OVERFLOWED BY 18 PIXELS" report on device).
    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // The dialog renders its title and, crucially, does not overflow
    // (overflow throws in widget tests and fails the test).
    expect(find.text('导入持仓数据'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'AI sim switch in settings persists and opens the AI paper-trading '
      'screen', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await pumpApp(tester);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('设置')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('section-ai-sim')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('section-ai-sim')));
    await tester.pump();
    expect(find.text('开启 AI 自主模拟盘'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('ai-sim-enabled-switch')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('ai-sim-enabled-switch')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('ai_sim_enabled'), isTrue);

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('open-ai-sim-tile')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('open-ai-sim-tile')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.descendant(
        of: find.byType(AiSimScreen),
        matching: find.text('AI 自主模拟盘'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AiSimScreen),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
  });

  testWidgets('模拟盘 exposes an entry to the AI paper-trading account', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final navBar = find.byType(NavigationBar);
    await tester.tap(find.descendant(of: navBar, matching: find.text('模拟盘')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('模拟盘 · 实盘对战'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('open-ai-sim-button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.descendant(
        of: find.byType(AiSimScreen),
        matching: find.text('AI 自主模拟盘'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AiSimScreen),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
  });
}
