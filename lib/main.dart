import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'features/ai_advisor/presentation/ai_diagnosis_screen.dart';
import 'features/ai_advisor/presentation/settings_screen.dart';
import 'features/market/presentation/market_screen.dart';
import 'features/monitor/domain/volatility_evaluator.dart';
import 'features/monitor/presentation/monitor_config_provider.dart';
import 'features/monitor/services/background_monitor_service.dart';
import 'features/monitor/services/notification_service.dart';
import 'features/portfolio/presentation/portfolio_screen.dart';
import 'features/settings/presentation/font_scale_provider.dart';
import 'features/sim_trading/presentation/sim_trading_screen.dart';
import 'features/skills/presentation/skill_market_screen.dart';
import 'features/splash/splash_gate.dart';

/// Native notification service shared by the UI and monitor wiring.
final notificationServiceProvider = Provider<NotificationService>((ref) {
  return NotificationService();
});

/// Volatility evaluator injected into [BackgroundMonitorService].
final volatilityEvaluatorProvider = Provider<VolatilityEvaluator>((ref) {
  return VolatilityEvaluator();
});

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final container = ProviderContainer();
  // Render the splash poster as the first frame, then bootstrap native
  // services behind it. The poster must be Flutter-rendered because the
  // Android 12+ system splash cannot show full-bleed images (and MIUI shows
  // a black screen for transparent splash layers).
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: AiStockMonitorApp(
        home: SplashGate(
          bootstrap: () => _bootstrap(container),
          child: const HomeShell(),
        ),
      ),
    ),
  );
}

/// Wires native services while the splash poster is visible.
///
/// Every platform channel call is wrapped so desktop runs and tests without
/// plugin implementations degrade gracefully instead of crashing.
Future<void> _bootstrap(ProviderContainer container) async {
  try {
    FlutterForegroundTask.initCommunicationPort();
  } catch (error, stackTrace) {
    debugPrint('main: initCommunicationPort failed: $error\n$stackTrace');
  }

  final notificationService = container.read(notificationServiceProvider);
  try {
    await notificationService.init();
  } catch (error, stackTrace) {
    debugPrint('main: NotificationService.init failed: $error\n$stackTrace');
  }

  try {
    final initialConfig = await container.read(monitorConfigProvider.future);
    final service = BackgroundMonitorService(
      repository: container.read(portfolioRepositoryProvider),
      quoteClient: container.read(quoteClientProvider),
      evaluator: container.read(volatilityEvaluatorProvider),
      notificationService: notificationService,
      configProvider: () =>
          container.read(monitorConfigProvider).value ?? initialConfig,
    );
    BackgroundMonitorService.instance = service;
    await service.startOrUpdateService(initialConfig);
    // Reflect the real service state in the holdings status line and ask the
    // running task for an immediate check, so the app opens with fresh data
    // even when the next repeat tick is minutes away.
    try {
      final running = await service.isRunning();
      container.read(watchStatusProvider.notifier).setRunning(running);
    } catch (error, stackTrace) {
      debugPrint('main: service state sync failed: $error\n$stackTrace');
    }
    BackgroundMonitorService.sendCheckNow();
  } catch (error, stackTrace) {
    debugPrint('main: monitor bootstrap failed: $error\n$stackTrace');
  }

  // Warm the app database while the splash poster is visible so the first
  // tab opens with its data already loaded.
  try {
    await container.read(appDatabaseProvider).database;
  } catch (error, stackTrace) {
    debugPrint('main: database warmup failed: $error\n$stackTrace');
  }
}

/// Root widget of the AI stock monitor app.
class AiStockMonitorApp extends ConsumerWidget {
  const AiStockMonitorApp({super.key, this.home = const HomeShell()});

  /// First screen shown after the optional splash phase.
  final Widget home;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(fontScaleProvider).value ?? 1.0;
    return MaterialApp(
      title: '灵犀盘',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      // Applies the user-chosen font scale on top of the system text
      // scaling, so accessibility settings keep working.
      builder: (context, child) {
        final systemFactor = MediaQuery.textScalerOf(context).scale(16) / 16;
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(systemFactor * scale),
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: home,
    );
  }
}

/// Three-tab shell: 持仓盯盘 / AI诊断 / 设置.
///
/// `WithForegroundTask` (flutter_foreground_task 11.0.3) must sit above the
/// [Scaffold]; when the foreground service is running it minimizes the app on
/// back press instead of closing it.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;

  /// Tabs are built lazily the first time they are opened and then kept alive
  /// by [IndexedStack] so each tab preserves its state while switching.
  final Set<int> _visitedTabs = <int>{0};

  @override
  Widget build(BuildContext context) {
    return WithForegroundTask(
      child: Scaffold(
        body: IndexedStack(
          index: _selectedIndex,
          children: <Widget>[
            const PortfolioScreen(),
            if (_visitedTabs.contains(1))
              const AiDiagnosisScreen()
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(2))
              const MarketScreen()
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(3))
              const SimTradingScreen()
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(4))
              const SkillMarketScreen()
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(5))
              const SettingsScreen()
            else
              const SizedBox.shrink(),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: (index) {
            if (index == _selectedIndex) {
              return;
            }
            setState(() {
              _selectedIndex = index;
              _visitedTabs.add(index);
            });
          },
          destinations: const <NavigationDestination>[
            NavigationDestination(
              icon: Icon(Icons.pie_chart_outline),
              selectedIcon: Icon(Icons.pie_chart),
              label: '持仓盯盘',
            ),
            NavigationDestination(
              icon: Icon(Icons.auto_awesome_outlined),
              selectedIcon: Icon(Icons.auto_awesome),
              label: 'AI诊断',
            ),
            NavigationDestination(
              icon: Icon(Icons.insights_outlined),
              selectedIcon: Icon(Icons.insights),
              label: '市场',
            ),
            NavigationDestination(
              icon: Icon(Icons.rocket_launch_outlined),
              selectedIcon: Icon(Icons.rocket_launch),
              label: '模拟盘',
            ),
            NavigationDestination(
              icon: Icon(Icons.extension_outlined),
              selectedIcon: Icon(Icons.extension),
              label: '技能',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: '设置',
            ),
          ],
        ),
      ),
    );
  }
}
