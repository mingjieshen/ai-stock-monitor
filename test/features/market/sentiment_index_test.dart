import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/market/domain/sentiment_index.dart';

void main() {
  group('computeSentimentScore', () {
    test('hot market scores high', () {
      final score = computeSentimentScore(
        limitUpCount: 80,
        limitDownCount: 0,
        breakCount: 5,
        maxConsecutiveBoards: 6,
        upCount: 4000,
        downCount: 800,
      );
      // 30 + 18 + ~14 + 20 + 15 ≈ 97
      expect(score, greaterThanOrEqualTo(90));
      expect(score, lessThanOrEqualTo(100));
    });

    test('cold market scores low', () {
      final score = computeSentimentScore(
        limitUpCount: 5,
        limitDownCount: 60,
        breakCount: 8,
        maxConsecutiveBoards: 1,
        upCount: 600,
        downCount: 4200,
      );
      // 1.9 + 3 + 0 + 0 + 0 ≈ 5
      expect(score, lessThan(20));
    });

    test('neutral market lands in the middle', () {
      final score = computeSentimentScore(
        limitUpCount: 40,
        limitDownCount: 8,
        breakCount: 10,
        maxConsecutiveBoards: 3,
        upCount: 2400,
        downCount: 2400,
      );
      // 15 + 9 + 9 + 10 + 9 ≈ 52
      expect(score, greaterThanOrEqualTo(40));
      expect(score, lessThan(65));
    });

    test('clamps to 0..100 and tolerates missing components', () {
      expect(
        computeSentimentScore(
          limitUpCount: 0,
          limitDownCount: 0,
          breakCount: 0,
          maxConsecutiveBoards: 0,
          upCount: 0,
          downCount: 0,
        ),
        greaterThanOrEqualTo(0),
      );
      expect(
        computeSentimentScore(
          limitUpCount: 1000,
          limitDownCount: 0,
          breakCount: 0,
          maxConsecutiveBoards: 10,
          upCount: 5000,
          downCount: 0,
        ),
        100,
      );
    });
  });

  group('SentimentSnapshot', () {
    test('computes tier label and break rate', () {
      final snapshot = buildSentimentSnapshot(
        limitUpCount: 50,
        limitDownCount: 5,
        breakCount: 17,
        maxConsecutiveBoards: 4,
        upCount: 3000,
        downCount: 1000,
      );
      expect(snapshot.breakRate, closeTo(25.37, 0.01));
      expect(snapshot.advanceDeclineRatio, closeTo(0.75, 0.001));
      expect(snapshot.tierLabel, isNotEmpty);
    });

    test('zero boards yields zero break rate and null ratio when no data', () {
      final snapshot = buildSentimentSnapshot(
        limitUpCount: 0,
        limitDownCount: 0,
        breakCount: 0,
        maxConsecutiveBoards: 0,
        upCount: 0,
        downCount: 0,
      );
      expect(snapshot.breakRate, 0);
      expect(snapshot.advanceDeclineRatio, isNull);
    });
  });
}
