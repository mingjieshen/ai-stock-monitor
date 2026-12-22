/// One stock in the limit-up / limit-down / break-board pool.
class LimitPoolStock {
  const LimitPoolStock({
    required this.code,
    required this.name,
    required this.price,
    required this.changePct,
    required this.amount,
    required this.turnoverRate,
    required this.floatMarketCap,
    required this.sealAmount,
    required this.consecutiveBoards,
    required this.breakCount,
    required this.industry,
    required this.firstSealTime,
  });

  final String code;
  final String name;

  /// Current price in 元.
  final double price;

  /// Change percentage (e.g. `10.01`).
  final double changePct;

  /// Turnover amount in 元.
  final double amount;

  /// Turnover rate percentage.
  final double turnoverRate;

  /// Float market cap in 元.
  final double floatMarketCap;

  /// Seal order amount (封单资金) in 元.
  final double sealAmount;

  /// Consecutive limit-up boards (连板数, e.g. `3`).
  final int consecutiveBoards;

  /// Times the board was broken today (炸板次数).
  final int breakCount;

  /// Industry plate (e.g. 农化制品).
  final String industry;

  /// First seal time as `HHmmss`, e.g. `102439`.
  final String firstSealTime;
}

/// A limit-up / limit-down / break-board pool for one trading day.
class LimitPool {
  const LimitPool({
    required this.date,
    required this.totalCount,
    required this.stocks,
  });

  /// Trading date as `yyyyMMdd`.
  final String date;

  /// Total number of stocks in the pool.
  final int totalCount;

  final List<LimitPoolStock> stocks;

  /// Highest consecutive-board count in the pool (连板高度), `0` when empty.
  int get maxConsecutiveBoards {
    var max = 0;
    for (final stock in stocks) {
      if (stock.consecutiveBoards > max) {
        max = stock.consecutiveBoards;
      }
    }
    return max;
  }
}

/// One dragon-tiger list (龙虎榜) entry.
class DragonTigerEntry {
  const DragonTigerEntry({
    required this.code,
    required this.name,
    required this.tradeDate,
    required this.explain,
    required this.closePrice,
    required this.changeRate,
    required this.netAmount,
    required this.buyAmount,
    required this.sellAmount,
    required this.accumAmount,
  });

  final String code;
  final String name;

  /// Trading date `yyyy-MM-dd`.
  final String tradeDate;

  /// Reason for listing (e.g. `2家机构买入，成功率48.17%`).
  final String explain;

  final double closePrice;

  /// Change percentage on the listing day.
  final double changeRate;

  /// Net billboard amount in 元 (positive = net buy).
  final double netAmount;

  final double buyAmount;
  final double sellAmount;

  /// Accumulated turnover on the listing day in 元.
  final double accumAmount;
}

/// Advance/decline counts for one index.
class AdvanceDecline {
  const AdvanceDecline({
    required this.indexName,
    required this.upCount,
    required this.downCount,
    required this.flatCount,
  });

  final String indexName;
  final int upCount;
  final int downCount;
  final int flatCount;
}

/// Main money flow of one index (大盘主力资金).
class IndexMoneyFlow {
  const IndexMoneyFlow({
    required this.indexName,
    required this.mainNetInflow,
    required this.mainNetPct,
  });

  final String indexName;

  /// Main-force net inflow in 元.
  final double mainNetInflow;

  /// Main-force net inflow ratio percentage.
  final double mainNetPct;
}

/// Per-stock money flow from the Sina endpoint.
class StockMoneyFlow {
  const StockMoneyFlow({
    required this.date,
    required this.avgPrice,
    required this.changeRatio,
    required this.turnoverRate,
    required this.netAmount,
    required this.netRatio,
    required this.mainNet,
    required this.mainNetRatio,
    required this.mainDegree,
    required this.consecutiveInflowDays,
  });

  /// Trading date `yyyy-MM-dd`.
  final String date;

  /// Volume-weighted average price.
  final double avgPrice;

  /// Change ratio (e.g. `0.0233` = +2.33%).
  final double changeRatio;

  /// Turnover rate percentage.
  final double turnoverRate;

  /// Total net inflow in 元.
  final double netAmount;

  /// Net inflow ratio.
  final double netRatio;

  /// Main-force net inflow in 元 (r0_net).
  final double mainNet;

  /// Main-force net inflow ratio.
  final double mainNetRatio;

  /// Main-force compass degree (主力罗盘度, ~0-100).
  final double mainDegree;

  /// Consecutive days of main-force inflow.
  final int consecutiveInflowDays;
}

/// One analyst research report (研报).
/// One industry-sector row with quote + main-force money flow.
class SectorFlow {
  const SectorFlow({
    required this.code,
    required this.name,
    required this.indexValue,
    required this.changePct,
    required this.mainNetInflow,
    required this.mainNetPct,
  });

  /// Eastmoney sector code (e.g. `BK0427`).
  final String code;

  /// Sector display name (e.g. 公用事业).
  final String name;

  /// Sector index value.
  final double indexValue;

  /// Change percentage today.
  final double changePct;

  /// Main-force net inflow in 元.
  final double mainNetInflow;

  /// Main-force net inflow ratio percentage.
  final double mainNetPct;
}

class ResearchReport {
  const ResearchReport({
    required this.title,
    required this.stockName,
    required this.stockCode,
    required this.orgName,
    required this.publishDate,
    required this.ratingName,
    required this.researcher,
    required this.thisYearEps,
    required this.thisYearPe,
    this.infoCode = '',
  });

  final String title;
  final String stockName;
  final String stockCode;
  final String orgName;

  /// Publish date `yyyy-MM-dd HH:mm:ss`.
  final String publishDate;

  /// Rating e.g. `买入` / `增持`.
  final String ratingName;

  final String researcher;

  /// Predicted EPS this year (`--` when unknown).
  final String thisYearEps;

  /// Predicted PE this year (`--` when unknown).
  final String thisYearPe;

  /// Eastmoney info code used to address the full-text page (e.g.
  /// `AP202611191831864270`).
  final String infoCode;
}
