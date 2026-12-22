import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_stock_monitor/features/sim_trading/data/ai_sim_settings_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('AI paper-trading switch defaults to off', () async {
    final repository = AiSimSettingsRepository();
    expect(await repository.isEnabled(), isFalse);
  });

  test('setEnabled persists the switch across repository instances', () async {
    final repository = AiSimSettingsRepository();
    await repository.setEnabled(true);
    expect(await repository.isEnabled(), isTrue);

    // A fresh instance (the background isolate's view) sees the same value.
    final other = AiSimSettingsRepository();
    expect(await other.isEnabled(), isTrue);

    await other.setEnabled(false);
    expect(await repository.isEnabled(), isFalse);
  });
}
