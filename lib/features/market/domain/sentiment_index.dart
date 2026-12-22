/// Market sentiment components collected by the market screen.
class SentimentSnapshot {
  const SentimentSnapshot({
    required this.limitUpCount,
    required this.limitDownCount,
    required this.breakCount,
    required this.maxConsecutiveBoards,
    required this.upCount,
    required this.downCount,
    required this.score,
  });

  /// 涨停家数 (沪深京合计).
  final int limitUpCount;

  /// 跌停家数.
  final int limitDownCount;

  /// 炸板家数.
  final int breakCount;

  /// 连板高度(最高连板数).
  final int maxConsecutiveBoards;

  /// 上涨家数.
  final int upCount;

  /// 下跌家数.
  final int downCount;

  /// 0-100 sentiment score (higher = more bullish).
  final int score;

  /// Qualitative tier for [score].
  String get tierLabel {
    if (score < 20) {
      return '冰点';
    }
    if (score < 40) {
      return '低迷';
    }
    if (score < 60) {
      return '中性';
    }
    if (score < 80) {
      return '活跃';
    }
    return '亢奋';
  }

  /// 炸板率 percentage (0-100), or `0` when no boards fired at all.
  double get breakRate {
    final total = limitUpCount + breakCount;
    if (total <= 0) {
      return 0;
    }
    return breakCount / total * 100;
  }

  /// 涨跌比 (up / down); `null` when no reference data.
  double? get advanceDeclineRatio {
    if (upCount <= 0 && downCount <= 0) {
      return null;
    }
    final total = upCount + downCount;
    if (total <= 0) {
      return null;
    }
    return upCount / total;
  }
}

/// Computes a transparent 0-100 market sentiment score from the raw
/// components. Pure and deterministic for testing.
///
/// Weights:
/// - 涨停家数(0-30):`min(limitUp / 80, 1) * 30`
/// - 连板高度(0-20):1 板 3 分,每多一板 +3 分,封顶 20
/// - 炸板率(0-15):炸板率 ≤15% 满分,>60% 零分,线性过渡
/// - 涨跌家数(0-20):上涨占比 20%→0 分,50%→10 分,80%→20 分,线性
/// - 跌停家数(0-15):0 家满分,≥20 家 0 分,线性过渡
int computeSentimentScore({
  required int limitUpCount,
  required int limitDownCount,
  required int breakCount,
  required int maxConsecutiveBoards,
  required int upCount,
  required int downCount,
}) {
  // 涨停家数 0-30
  final limitUpScore = (limitUpCount / 80).clamp(0.0, 1.0) * 30;

  // 连板高度 0-20:每板 3 分,7 板及以上满分。
  final boardScore = (maxConsecutiveBoards * 3).clamp(0, 20).toDouble();

  // 炸板率 0-15:≤15% 满分,≥60% 零分。
  final totalBoards = limitUpCount + breakCount;
  final breakRate = totalBoards <= 0 ? 0.0 : breakCount / totalBoards;
  final breakScore =
      ((0.60 - breakRate) / (0.60 - 0.15)).clamp(0.0, 1.0) * 15;

  // 涨跌家数 0-20:上涨占比 0.2→0 分,0.8→20 分。
  final adTotal = upCount + downCount;
  final adRatio = adTotal <= 0 ? 0.5 : upCount / adTotal;
  final adScore = ((adRatio - 0.2) / (0.8 - 0.2)).clamp(0.0, 1.0) * 20;

  // 跌停家数 0-15:0 家满分,≥20 家零分。
  final limitDownScore =
      (1 - (limitDownCount / 20).clamp(0.0, 1.0)) * 15;

  final raw =
      limitUpScore + boardScore + breakScore + adScore + limitDownScore;
  return raw.round().clamp(0, 100);
}

/// Builds a [SentimentSnapshot] from raw market components.
SentimentSnapshot buildSentimentSnapshot({
  required int limitUpCount,
  required int limitDownCount,
  required int breakCount,
  required int maxConsecutiveBoards,
  required int upCount,
  required int downCount,
}) {
  return SentimentSnapshot(
    limitUpCount: limitUpCount,
    limitDownCount: limitDownCount,
    breakCount: breakCount,
    maxConsecutiveBoards: maxConsecutiveBoards,
    upCount: upCount,
    downCount: downCount,
    score: computeSentimentScore(
      limitUpCount: limitUpCount,
      limitDownCount: limitDownCount,
      breakCount: breakCount,
      maxConsecutiveBoards: maxConsecutiveBoards,
      upCount: upCount,
      downCount: downCount,
    ),
  );
}
