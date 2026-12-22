import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_stock_monitor/features/settings/data/font_scale_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('loads the default scale when nothing is persisted', () async {
    final repository = FontScaleRepository();
    expect(await repository.loadScale(), FontScaleRepository.defaultScale);
  });

  test('round-trips a saved scale', () async {
    final repository = FontScaleRepository();
    await repository.saveScale(1.3);
    expect(await repository.loadScale(), 1.3);
  });

  test('falls back to the default for out-of-range persisted values', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      FontScaleRepository.fontScaleKey: 9.9,
    });
    final repository = FontScaleRepository();
    expect(await repository.loadScale(), FontScaleRepository.defaultScale);
  });
}
