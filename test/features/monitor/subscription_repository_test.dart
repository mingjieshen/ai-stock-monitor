import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_stock_monitor/features/monitor/data/subscription_repository.dart';

void main() {
  late SubscriptionRepository repository;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    repository = SubscriptionRepository();
  });

  test('announce/research toggles default off and persist', () async {
    expect(await repository.isAnnounceNotifyEnabled(), isFalse);
    expect(await repository.isResearchNotifyEnabled(), isFalse);
    await repository.setAnnounceNotifyEnabled(true);
    await repository.setResearchNotifyEnabled(true);
    expect(await repository.isAnnounceNotifyEnabled(), isTrue);
    expect(await repository.isResearchNotifyEnabled(), isTrue);
  });

  test('announce cursor round-trips', () async {
    expect(await repository.getAnnounceCursor(), isEmpty);
    await repository.setAnnounceCursor(<String, String>{
      '600519': '2026-12-18 06:43:13',
      '000001': '2026-12-17 20:00:00',
    });
    final cursor = await repository.getAnnounceCursor();
    expect(cursor['600519'], '2026-12-18 06:43:13');
    expect(cursor, hasLength(2));
  });

  test('research cursor round-trips and survives malformed storage', () async {
    await repository.setResearchCursor(<String, String>{
      '600519': '2026-11-19 00:00:00',
    });
    expect((await repository.getResearchCursor())['600519'], '2026-11-19 00:00:00');

    SharedPreferences.setMockInitialValues(<String, Object>{
      SubscriptionRepository.researchCursorKey: 'not json',
    });
    expect(await repository.getResearchCursor(), isEmpty);
  });

  test('auto review settings default and persist', () async {
    expect(await repository.isAutoReviewEnabled(), isFalse);
    expect(await repository.getAutoReviewTime(), '16:00');
    expect(await repository.getLastAutoReviewDate(), isNull);

    await repository.setAutoReviewEnabled(true);
    await repository.setAutoReviewTime('15:30');
    await repository.setLastAutoReviewDate('2026-12-18');

    expect(await repository.isAutoReviewEnabled(), isTrue);
    expect(await repository.getAutoReviewTime(), '15:30');
    expect(await repository.getLastAutoReviewDate(), '2026-12-18');
  });

  test('AI insight toggle defaults on and persists', () async {
    expect(await repository.isAlertAiInsightEnabled(), isTrue);

    await repository.setAlertAiInsightEnabled(false);
    expect(await repository.isAlertAiInsightEnabled(), isFalse);

    await repository.setAlertAiInsightEnabled(true);
    expect(await repository.isAlertAiInsightEnabled(), isTrue);
  });

  test('speech toggle defaults off and persists', () async {
    expect(await repository.isAlertSpeechEnabled(), isFalse);

    await repository.setAlertSpeechEnabled(true);
    expect(await repository.isAlertSpeechEnabled(), isTrue);

    await repository.setAlertSpeechEnabled(false);
    expect(await repository.isAlertSpeechEnabled(), isFalse);
  });
}
