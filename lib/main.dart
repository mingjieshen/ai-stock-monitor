import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'features/ai_advisor/presentation/ai_diagnosis_screen.dart';
import 'features/ai_advisor/presentation/settings_screen.dart';
import 'features/monitor/domain/volatility_evaluator.dart';
import 'features/monitor/services/background_monitor_service.dart';
import 'features/monitor/services/notification_service.dart';
import 'features/portfolio/presentation/portfolio_screen.dart';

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
  await _bootstrap(container);

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const AiStockMonitorApp(),
    ),
  );
}

/// Wires native services before the first frame.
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
  } catch (error, stackTrace) {
    debugPrint('main: monitor bootstrap failed: $error\n$stackTrace');
  }
}

/// Root widget of the AI stock monitor app.
class AiStockMonitorApp extends StatelessWidget {
  const AiStockMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AI 股票盯盘',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      home: const HomeShell(),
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
