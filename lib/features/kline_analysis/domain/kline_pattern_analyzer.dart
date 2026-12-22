import 'dart:math' as math;

import '../../portfolio/domain/kline_bar.dart';

/// Direction of a K-line finding (A-share coloring: 看涨红, 看跌绿).
enum FindingDirection { bullish, bearish, neutral }

/// Which part of the analysis produced a finding.
enum FindingCategory { singleBar, comboPattern, movingAverage, volumePrice }

/// One recognized signal, carrying both a professional meaning and a
/// beginner-friendly plain-language explanation.
class KlineFinding {
  const KlineFinding({
    required this.category,
    required this.name,
    required this.direction,
    required this.meaning,
    required this.plainTalk,
    this.confidence = 2,
  });

  final FindingCategory category;
  final String name;
  final FindingDirection direction;

  /// One-line professional description.
  final String meaning;

  /// Beginner-friendly explanation of what it means and what to watch.
  final String plainTalk;

  /// 1-3 (higher = more textbook-conformant).
  final int confidence;

  String get categoryLabel => switch (category) {
    FindingCategory.singleBar => '单根K线',
    FindingCategory.comboPattern => '组合形态',
    FindingCategory.movingAverage => '均线系统',
    FindingCategory.volumePrice => '量价关系',
  };

  String get directionLabel => switch (direction) {
    FindingDirection.bullish => '看涨',
    FindingDirection.bearish => '看跌',
    FindingDirection.neutral => '中性',
  };
}

/// Structured result of the local K-line pattern analysis.
class KlineAnalysisResult {
  const KlineAnalysisResult({
    this.findings = const <KlineFinding>[],
    this.ma5,
    this.ma10,
    this.ma20,
    this.ma60,
    this.support20d,
    this.resistance20d,
    this.volumeRatio,
    this.aboveMa20,
  });

  final List<KlineFinding> findings;
  final double? ma5;
  final double? ma10;
  final double? ma20;
  final double? ma60;
  final double? support20d;
  final double? resistance20d;

  /// Last bar volume / 5-day average volume (量比近似).
  final double? volumeRatio;

  /// Whether the latest close sits above the 20-day MA.
  final bool? aboveMa20;

  bool get isEmpty => findings.isEmpty;
}

/// Pure-rule K-line pattern engine for beginners.
///
/// Recognizes classic single-bar and combination candlestick patterns, MA
/// arrangement / crosses, volume-price behavior and support-resistance
/// reference levels, all from the daily bars alone. Deterministic and
/// offline; the AI layer only translates these facts into plain language.
class KlinePatternAnalyzer {
  const KlinePatternAnalyzer._();

  /// Minimum bars required for a meaningful analysis.
  static const int minBars = 25;

  /// Maximum findings reported (most important first).
  static const int maxFindings = 6;

  static KlineAnalysisResult analyze(List<KlineBar> bars) {
    if (bars.length < minBars) {
      return const KlineAnalysisResult();
    }
    final closes = <double>[for (final bar in bars) bar.close];
    final opens = <double>[for (final bar in bars) bar.open];
    final volumes = <double>[for (final bar in bars) bar.volume];
    final lastIndex = bars.length - 1;
    final close = closes[lastIndex];

    final ma5 = simpleMovingAverage(closes, 5, lastIndex);
    final ma10 = simpleMovingAverage(closes, 10, lastIndex);
    final ma20 = simpleMovingAverage(closes, 20, lastIndex);
    final ma60 = simpleMovingAverage(closes, 60, lastIndex);

    // Context: above/below the 20-day MA, and 5-bar momentum.
    final aboveMa20 = ma20 == null ? null : close > ma20;
    final declined = close < closes[lastIndex - 5] ||
        (aboveMa20 != null && !aboveMa20);
    final risen = close > closes[lastIndex - 5] ||
        (aboveMa20 != null && aboveMa20);

    // Average body over the last 20 bars (reference for 大阳/大阴线).
    var bodySum = 0.0;
    var bodyCount = 0;
    for (var i = bars.length - 20; i < bars.length; i++) {
      final body = (closes[i] - opens[i]).abs();
      if (body > 0) {
        bodySum += body;
        bodyCount++;
      }
    }
    final avgBody = bodyCount == 0 ? 0.0 : bodySum / bodyCount;

    // Average volume over the last 5 bars.
    var volumeSum = 0.0;
    for (var i = bars.length - 5; i < bars.length; i++) {
      volumeSum += volumes[i];
    }
    final avgVol5 = volumeSum / 5;
    final volumeRatio = avgVol5 <= 0 ? null : volumes[lastIndex] / avgVol5;

    final findings = <KlineFinding>[];

    void add(KlineFinding finding) {
      if (findings.length >= maxFindings) {
        return;
      }
      findings.add(finding);
    }

    // ---------------------------------------------------------------------
    // Combination patterns (highest priority, evaluated first)
    // ---------------------------------------------------------------------
    final b0 = bars[lastIndex];
    final b1 = bars[lastIndex - 1];
    final b2 = bars[lastIndex - 2];

    final combo = _comboPatterns(b0, b1, b2, declined, risen);
    for (final finding in combo) {
      add(finding);
    }

    // ---------------------------------------------------------------------
    // Single-bar patterns
    // ---------------------------------------------------------------------
    for (final finding in _singleBarPatterns(b0, avgBody, declined, risen)) {
      add(finding);
    }

    // ---------------------------------------------------------------------
    // Moving-average system
    // ---------------------------------------------------------------------
    for (final finding in _movingAverageFindings(
      closes,
      ma5,
      ma10,
      ma20,
      ma60,
      close,
    )) {
      add(finding);
    }

    // ---------------------------------------------------------------------
    // Volume-price behavior
    // ---------------------------------------------------------------------
    for (final finding in _volumeFindings(
      bars,
      volumeRatio,
      aboveMa20,
      close,
      opens[lastIndex],
    )) {
      add(finding);
    }

    // Support / resistance references (last 20 bars).
    var support = bars[bars.length - 20].low;
    var resistance = bars[bars.length - 20].high;
    for (var i = bars.length - 19; i < bars.length; i++) {
      support = math.min(support, bars[i].low);
      resistance = math.max(resistance, bars[i].high);
    }

    return KlineAnalysisResult(
      findings: findings,
      ma5: ma5,
      ma10: ma10,
      ma20: ma20,
      ma60: ma60,
      support20d: support,
      resistance20d: resistance,
      volumeRatio: volumeRatio,
      aboveMa20: aboveMa20,
    );
  }

  // -----------------------------------------------------------------------
  // Combination patterns
  // -----------------------------------------------------------------------

  static List<KlineFinding> _comboPatterns(
    KlineBar b0,
    KlineBar b1,
    KlineBar b2,
    bool declined,
    bool risen,
  ) {
    final findings = <KlineFinding>[];

    final b0Body = b0.close - b0.open; // >0 bullish
    final b1Body = b1.close - b1.open;
    final b2Body = b2.close - b2.open;
    final b1Mid = (b1.open + b1.close) / 2;

    // 红三兵: three consecutive rising bullish bars, each opening inside the
    // previous body.
    if (b2Body > 0 &&
        b1Body > 0 &&
        b0Body > 0 &&
        b1.close > b2.close &&
        b0.close > b1.close &&
        b1.open >= b2.open &&
        b1.open <= b2.close &&
        b0.open >= b1.open &&
        b0.open <= b1.close) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '红三兵',
          direction: FindingDirection.bullish,
          meaning: '连续三根阳线,收盘价逐日创新高',
          plainTalk: '买方的力量一波比一波强,连续三天把价格往上推,'
              '是趋势转强的信号;出现在下跌之后更有参考价值。',
          confidence: 3,
        ),
      );
    }

    // 三只乌鸦: mirror image.
    if (b2Body < 0 &&
        b1Body < 0 &&
        b0Body < 0 &&
        b1.close < b2.close &&
        b0.close < b1.close &&
        b1.open <= b2.open &&
        b1.open >= b2.close &&
        b0.open <= b1.open &&
        b0.open >= b1.close) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '三只乌鸦',
          direction: FindingDirection.bearish,
          meaning: '连续三根阴线,收盘价逐日创新低',
          plainTalk: '卖方的力量连续三天占上风,价格一路走低,'
              '是趋势转弱的信号,持有的话要多加小心。',
          confidence: 3,
        ),
      );
    }

    // 早晨之星: big bearish, small-body gap down, big bullish closing above
    // the first bar's midpoint. Requires a decline before it.
    if (declined &&
        b2Body < 0 &&
        (b2.close - b2.open).abs() >= (b1.close - b1.open).abs() * 1.5 &&
        (b1.close - b1.open).abs() <= (b2.close - b2.open).abs() * 0.5 &&
        b0Body > 0 &&
        b0.close > (b2.open + b2.close) / 2) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '早晨之星',
          direction: FindingDirection.bullish,
          meaning: '大阴线后接小实体,再收大阳线收复一半以上失地',
          plainTalk: '跌着跌着卖不动了(中间那根小K线),然后买方突然发力'
              '把价格拉回来,像黑夜后的晨星,是常见的见底信号。',
          confidence: 2,
        ),
      );
    }

    // 黄昏之星: mirror image, after a rise.
    if (risen &&
        b2Body > 0 &&
        (b2.close - b2.open).abs() >= (b1.close - b1.open).abs() * 1.5 &&
        (b1.close - b1.open).abs() <= (b2.close - b2.open).abs() * 0.5 &&
        b0Body < 0 &&
        b0.close < (b2.open + b2.close) / 2) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '黄昏之星',
          direction: FindingDirection.bearish,
          meaning: '大阳线后接小实体,再收大阴线跌破前阳线中点',
          plainTalk: '涨着涨着买不动了,然后卖方发力把价格砸下来,'
              '像黄昏的星星,是常见的见顶警示,别追高。',
          confidence: 2,
        ),
      );
    }

    // 看涨吞没: bearish bar fully engulfed by a bullish bar, after decline.
    if (declined &&
        b1Body < 0 &&
        b0Body > 0 &&
        b0.open <= b1.close &&
        b0.close >= b1.open &&
        (b0.close - b0.open) > (b1.open - b1.close)) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '看涨吞没',
          direction: FindingDirection.bullish,
          meaning: '阳线实体完全吞没前一根阴线实体',
          plainTalk: '昨天还在跌,今天一根大阳线把昨天的跌幅全部吃掉了,'
              '说明买方重新夺回控制权,是反转信号。',
          confidence: 3,
        ),
      );
    }

    // 看跌吞没: mirror image, after rise.
    if (risen &&
        b1Body > 0 &&
        b0Body < 0 &&
        b0.open >= b1.close &&
        b0.close <= b1.open &&
        (b0.open - b0.close) > (b1.close - b1.open)) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '看跌吞没',
          direction: FindingDirection.bearish,
          meaning: '阴线实体完全吞没前一根阳线实体',
          plainTalk: '昨天还在涨,今天一根大阴线把昨天的涨幅全部吃掉了,'
              '卖方夺回控制权,上涨可能要告一段落。',
          confidence: 3,
        ),
      );
    }

    // 乌云盖顶: strong bullish then a bearish bar opening above the prior
    // close and closing below its midpoint.
    if (risen &&
        b1Body > 0 &&
        b0Body < 0 &&
        b0.open > b1.close &&
        b0.close < b1Mid) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '乌云盖顶',
          direction: FindingDirection.bearish,
          meaning: '大阳线后高开低走,收盘跌破前阳线中点',
          plainTalk: '本来涨得好好的,今天高开却一路走低,'
              '收盘跌回昨天一半以下,像乌云压顶,上涨势头被浇了一盆冷水。',
          confidence: 2,
        ),
      );
    }

    // 曙光初现: strong bearish then a bullish bar opening below the prior
    // close and closing above its midpoint.
    if (declined &&
        b1Body < 0 &&
        b0Body > 0 &&
        b0.open < b1.close &&
        b0.close > b1Mid) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.comboPattern,
          name: '曙光初现',
          direction: FindingDirection.bullish,
          meaning: '大阴线后低开高走,收盘收复前阴线一半以上',
          plainTalk: '昨天大跌,今天低开后一路拉回,收盘站回昨天一半以上,'
              '像黎明前的曙光,是跌势可能止住的信号。',
          confidence: 2,
        ),
      );
    }

    return findings;
  }

  // -----------------------------------------------------------------------
  // Single-bar patterns
  // -----------------------------------------------------------------------

  static List<KlineFinding> _singleBarPatterns(
    KlineBar bar,
    double avgBody,
    bool declined,
    bool risen,
  ) {
    final findings = <KlineFinding>[];
    final open = bar.open;
    final close = bar.close;
    final high = bar.high;
    final low = bar.low;
    final body = (close - open).abs();
    final range = high - low;
    final upperShadow = high - math.max(open, close);
    final lowerShadow = math.min(open, close) - low;
    final isBullish = close >= open;

    if (range <= 0) {
      return findings;
    }

    // 十字星: tiny body with visible shadows.
    if (body <= range * 0.12 && range > 0) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.singleBar,
          name: '十字星',
          direction: FindingDirection.neutral,
          meaning: '开盘价与收盘价几乎相同,上下影线明显',
          plainTalk: '买卖双方打了一整天,收盘又回到开盘价附近,'
              '谁也没赢——市场在犹豫。出现在大涨或大跌之后,'
              '往往意味着原来的趋势可能要变。',
          confidence: 2,
        ),
      );
      return findings; // A doji dominates other single-bar readings.
    }

    // 锤子线 / 上吊线: long lower shadow (>= 2x body), tiny upper shadow.
    final hammerShape = body > 0 &&
        lowerShadow >= body * 2 &&
        upperShadow <= body * 0.4;
    if (hammerShape && declined) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.singleBar,
          name: '锤子线',
          direction: FindingDirection.bullish,
          meaning: '下影线远长于实体,实体位于K线上部',
          plainTalk: '盘中一度大跌,但又被买盘拉了回来,留下长长的下影线,'
              '像一把锤子砸出底部——跌不下去的迹象,常出现在下跌末端。',
          confidence: 3,
        ),
      );
    } else if (hammerShape && risen) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.singleBar,
          name: '上吊线',
          direction: FindingDirection.bearish,
          meaning: '上涨后出现长下影线小实体',
          plainTalk: '形状和锤子线一样,但它出现在上涨之后——'
              '盘中砸下去又拉回,像"吊着最后一口气",要警惕是涨势末端的诱多。',
          confidence: 2,
        ),
      );
    }

    // 倒锤子 / 射击之星: long upper shadow (>= 2x body), tiny lower shadow.
    final invertedShape = body > 0 &&
        upperShadow >= body * 2 &&
        lowerShadow <= body * 0.4;
    if (invertedShape && declined) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.singleBar,
          name: '倒锤子',
          direction: FindingDirection.bullish,
          meaning: '上影线远长于实体,实体位于K线下部',
          plainTalk: '盘中冲高被打回,但买方已经敢出手试探了,'
              '出现在下跌之后,是可能见底的信号——不过要等第二天确认。',
          confidence: 2,
        ),
      );
    } else if (invertedShape && risen) {
      findings.add(
        const KlineFinding(
          category: FindingCategory.singleBar,
          name: '射击之星',
          direction: FindingDirection.bearish,
          meaning: '上涨后出现长上影线小实体',
          plainTalk: '盘中冲高后被狠狠打回,像流星划过——'
              '上方抛压很重,出现在上涨之后是见顶警示,别追高。',
          confidence: 3,
        ),
      );
    }

    // 大阳线 / 大阴线.
    if (avgBody > 0 && body >= avgBody * 1.6) {
      if (isBullish) {
        findings.add(
          const KlineFinding(
            category: FindingCategory.singleBar,
            name: '大阳线',
            direction: FindingDirection.bullish,
            meaning: '实体明显大于近期平均实体',
            plainTalk: '买方全天占绝对优势,把价格大幅推高。'
                '强势是好事,但已经大涨后的大阳线也可能是"最后的疯狂",别追高。',
            confidence: 2,
          ),
        );
      } else {
        findings.add(
          const KlineFinding(
            category: FindingCategory.singleBar,
            name: '大阴线',
            direction: FindingDirection.bearish,
            meaning: '实体明显大于近期平均实体',
            plainTalk: '卖方全天占绝对优势,价格被大幅打压。'
                '恐慌时别急着抄底,等企稳信号出现更稳妥。',
            confidence: 2,
          ),
        );
      }
    }

    // 光头光脚: no shadows at all (within tolerance).
    final shadowTolerance = range * 0.03;
    if (upperShadow <= shadowTolerance && lowerShadow <= shadowTolerance) {
      findings.add(
        KlineFinding(
          category: FindingCategory.singleBar,
          name: isBullish ? '光头光脚阳线' : '光头光脚阴线',
          direction: isBullish
              ? FindingDirection.bullish
              : FindingDirection.bearish,
          meaning: '没有上下影线,开/收盘即最高/最低',
          plainTalk: isBullish
              ? '从开盘涨到收盘,一路没有回头,买方极其坚决。'
              : '从开盘跌到收盘,一路没有抵抗,卖方极其坚决。',
          confidence: 1,
        ),
      );
    }

    return findings;
  }

  // -----------------------------------------------------------------------
  // Moving-average findings
  // -----------------------------------------------------------------------

  static List<KlineFinding> _movingAverageFindings(
    List<double> closes,
    double? ma5,
    double? ma10,
    double? ma20,
    double? ma60,
    double close,
  ) {
    final findings = <KlineFinding>[];

    if (ma5 != null && ma10 != null && ma20 != null && ma60 != null) {
      if (ma5 > ma10 && ma10 > ma20 && ma20 > ma60) {
        findings.add(
          const KlineFinding(
            category: FindingCategory.movingAverage,
            name: '均线多头排列',
            direction: FindingDirection.bullish,
            meaning: 'MA5 > MA10 > MA20 > MA60,且依次向上',
            plainTalk: '短期、中期、长期成本线从上往下排开,'
                '各个周期的持仓者都在赚钱,趋势向好——顺势而为,不轻易猜顶。',
            confidence: 3,
          ),
        );
      } else if (ma5 < ma10 && ma10 < ma20 && ma20 < ma60) {
        findings.add(
          const KlineFinding(
            category: FindingCategory.movingAverage,
            name: '均线空头排列',
            direction: FindingDirection.bearish,
            meaning: 'MA5 < MA10 < MA20 < MA60,且依次向下',
            plainTalk: '各个周期的持仓者大多被套,反弹容易遇抛压,'
                '趋势偏弱——别急着抄底,等均线走平再说。',
            confidence: 3,
          ),
        );
      }

      // 均线粘合: short/mid MAs within 1% of each other.
      final maBand = <double>[ma5, ma10, ma20];
      maBand.sort();
      if ((maBand.last - maBand.first) / maBand.first <= 0.01) {
        findings.add(
          const KlineFinding(
            category: FindingCategory.movingAverage,
            name: '均线粘合',
            direction: FindingDirection.neutral,
            meaning: 'MA5/10/20 几乎重合',
            plainTalk: '短期和中期的成本线挤在一起,说明大家成本差不多,'
                '多空暂时平衡——这种时候往往在酝酿方向选择,'
                '放量突破哪边就跟哪边。',
            confidence: 2,
          ),
        );
      }
    }

    // Recent crosses (within the last 3 bars).
    void checkCross(int fastPeriod, int slowPeriod) {
      final lastIndex = closes.length - 1;
      for (var i = lastIndex - 2; i <= lastIndex; i++) {
        if (i < 1) {
          continue;
        }
        final fastNow = simpleMovingAverage(closes, fastPeriod, i);
        final slowNow = simpleMovingAverage(closes, slowPeriod, i);
        final fastPrev = simpleMovingAverage(closes, fastPeriod, i - 1);
        final slowPrev = simpleMovingAverage(closes, slowPeriod, i - 1);
        if (fastNow == null ||
            slowNow == null ||
            fastPrev == null ||
            slowPrev == null) {
          continue;
        }
        if (fastPrev <= slowPrev && fastNow > slowNow) {
          findings.add(
            KlineFinding(
              category: FindingCategory.movingAverage,
              name: '均线金叉(MA$fastPeriod/$slowPeriod)',
              direction: FindingDirection.bullish,
              meaning: 'MA$fastPeriod 上穿 MA$slowPeriod',
              plainTalk: '短期成本线刚上穿长期成本线,'
                  '是常见的转强信号——但震荡行情里金叉也会有假信号,'
                  '最好配合放量一起看。',
              confidence: 2,
            ),
          );
          return;
        }
        if (fastPrev >= slowPrev && fastNow < slowNow) {
          findings.add(
            KlineFinding(
              category: FindingCategory.movingAverage,
              name: '均线死叉(MA$fastPeriod/$slowPeriod)',
              direction: FindingDirection.bearish,
              meaning: 'MA$fastPeriod 下穿 MA$slowPeriod',
              plainTalk: '短期成本线刚下穿长期成本线,'
                  '是常见的转弱信号——但也可能是洗盘,'
                  '重点看中长期均线是否也走坏。',
              confidence: 2,
            ),
          );
          return;
        }
      }
    }

    checkCross(5, 10);
    checkCross(10, 20);

    return findings;
  }

  // -----------------------------------------------------------------------
  // Volume-price findings
  // -----------------------------------------------------------------------

  static List<KlineFinding> _volumeFindings(
    List<KlineBar> bars,
    double? volumeRatio,
    bool? aboveMa20,
    double close,
    double open,
  ) {
    final findings = <KlineFinding>[];
    if (volumeRatio == null) {
      return findings;
    }
    final isBullish = close >= open;

    if (volumeRatio >= 3) {
      findings.add(
        KlineFinding(
          category: FindingCategory.volumePrice,
          name: '天量警示',
          direction: FindingDirection.neutral,
          meaning: '成交量达到近5日均量的 ${volumeRatio.toStringAsFixed(1)} 倍',
          plainTalk: '今天的成交量异常放大——多空分歧非常大。'
              '大涨后出天量要警惕见顶,大跌后出天量也可能是恐慌见底,'
              '关键看后面几天价格往哪边走。',
          confidence: 2,
        ),
      );
    } else if (volumeRatio >= 2) {
      findings.add(
        KlineFinding(
          category: FindingCategory.volumePrice,
          name: isBullish ? '放量上涨' : '放量下跌',
          direction: isBullish
              ? FindingDirection.bullish
              : FindingDirection.bearish,
          meaning: '成交量达到近5日均量的 ${volumeRatio.toStringAsFixed(1)} 倍',
          plainTalk: isBullish
              ? '价格上涨还有真金白银的成交量配合,说明买方是认真的,'
                    '比缩量上涨更可信;但位置高了也要防出货。'
              : '价格下跌还伴随大量抛售,说明卖方很坚决,'
                    '暂时别接飞刀,等抛压释放完。',
          confidence: 2,
        ),
      );
    }

    // 缩量回调: pullback on shrinking volume in an uptrend.
    if (!isBullish && volumeRatio <= 0.7 && aboveMa20 == true) {
      findings.add(
        KlineFinding(
          category: FindingCategory.volumePrice,
          name: '缩量回调',
          direction: FindingDirection.neutral,
          meaning: '价格回落但成交量明显萎缩',
          plainTalk: '涨多了歇一歇,而且卖的人不多(量缩了)——'
              '回调还算健康,只要不跌破关键均线,趋势可能延续。',
          confidence: 2,
        ),
      );
    }

    return findings;
  }
}
