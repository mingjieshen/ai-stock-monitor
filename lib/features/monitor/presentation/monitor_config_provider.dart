import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/monitor_config_repository.dart';
import '../domain/monitor_config.dart';
import '../services/background_monitor_service.dart';

/// Persistence for polling interval and alert thresholds. Override in tests
/// with an in-memory implementation to avoid touching `shared_preferences`.
final monitorConfigRepositoryProvider = Provider<MonitorConfigRepository>((
  ref,
) {
  return MonitorConfigRepository();
});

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
