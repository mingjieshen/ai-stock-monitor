import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/monitor/domain/auto_review_scheduler.dart';

void main() {
  group('AutoReviewScheduler.parseHhMm', () {
    test('parses valid HH:mm', () {
      expect(AutoReviewScheduler.parseHhMm('16:00'), 16 * 60);
      expect(AutoReviewScheduler.parseHhMm('0:05'), 5);
      expect(AutoReviewScheduler.parseHhMm('09:30'), 9 * 60 + 30);
    });

    test('rejects malformed values', () {
      expect(AutoReviewScheduler.parseHhMm(''), isNull);
      expect(AutoReviewScheduler.parseHhMm('25:00'), isNull);
      expect(AutoReviewScheduler.parseHhMm('16:60'), isNull);
      expect(AutoReviewScheduler.parseHhMm('4pm'), isNull);
    });
  });

  group('AutoReviewScheduler.shouldRun', () {
    test('runs once after the scheduled time on a weekday', () {
      expect(
        AutoReviewScheduler.shouldRun(
          now: DateTime(2026, 12, 18, 16, 5), // Friday
          enabled: true,
          scheduledTime: '16:00',
          lastRunDate: null,
        ),
        isTrue,
      );
      expect(
        AutoReviewScheduler.shouldRun(
          now: DateTime(2026, 12, 18, 17, 0),
          enabled: true,
          scheduledTime: '16:00',
          lastRunDate: '2026-12-18',
        ),
        isFalse,
      );
    });

    test('does not run before the scheduled time or when disabled', () {
      expect(
        AutoReviewScheduler.shouldRun(
          now: DateTime(2026, 12, 18, 15, 59),
          enabled: true,
          scheduledTime: '16:00',
          lastRunDate: null,
        ),
        isFalse,
      );
      expect(
        AutoReviewScheduler.shouldRun(
          now: DateTime(2026, 12, 18, 16, 5),
          enabled: false,
          scheduledTime: '16:00',
          lastRunDate: null,
        ),
        isFalse,
      );
    });

    test('never runs on weekends', () {
      expect(
        AutoReviewScheduler.shouldRun(
          now: DateTime(2026, 12, 19, 16, 5), // Saturday
          enabled: true,
          scheduledTime: '16:00',
          lastRunDate: null,
        ),
        isFalse,
      );
    });

    test('runs again on a new day', () {
      expect(
        AutoReviewScheduler.shouldRun(
          now: DateTime(2026, 12, 18, 16, 5),
          enabled: true,
          scheduledTime: '16:00',
          lastRunDate: '2026-12-17',
        ),
        isTrue,
      );
    });

    test('formatDate produces yyyy-MM-dd', () {
      expect(
        AutoReviewScheduler.formatDate(DateTime(2026, 12, 8)),
        '2026-12-08',
      );
    });
  });
}
