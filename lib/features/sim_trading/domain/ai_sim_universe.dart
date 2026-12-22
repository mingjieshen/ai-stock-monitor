/// One entry in a built-in quote universe.
class AiSimCandidate {
  const AiSimCandidate(this.fullSymbol, this.name);

  /// Market-prefixed symbol, e.g. `sh600036`.
  final String fullSymbol;

  /// Fallback display name (live quotes carry the authoritative name).
  final String name;
}

/// Liquid A-share stocks and ETFs offered to the AI as its default candidate
/// pool.
///
/// The list favours widely followed, affordable names (a ¥100,000 account
/// cannot buy one lot of a ¥1,500 stock) plus broad-based ETFs for defensive
/// or market-beta exposure. The AI may still propose other valid A-share
/// codes; they are validated against live quotes before any trade executes.
const List<AiSimCandidate> aiSimCandidatePool = <AiSimCandidate>[
  AiSimCandidate('sz300750', '宁德时代'),
  AiSimCandidate('sz002594', '比亚迪'),
  AiSimCandidate('sh600036', '招商银行'),
  AiSimCandidate('sh601318', '中国平安'),
  AiSimCandidate('sz000858', '五粮液'),
  AiSimCandidate('sh600900', '长江电力'),
  AiSimCandidate('sz000333', '美的集团'),
  AiSimCandidate('sh688981', '中芯国际'),
  AiSimCandidate('sh600276', '恒瑞医药'),
  AiSimCandidate('sz300059', '东方财富'),
  AiSimCandidate('sh600030', '中信证券'),
  AiSimCandidate('sh601899', '紫金矿业'),
  AiSimCandidate('sh601857', '中国石油'),
  AiSimCandidate('sh601398', '工商银行'),
  AiSimCandidate('sz002475', '立讯精密'),
  AiSimCandidate('sz002415', '海康威视'),
  AiSimCandidate('sh603259', '药明康德'),
  AiSimCandidate('sz300308', '中际旭创'),
  AiSimCandidate('sz000725', '京东方A'),
  AiSimCandidate('sh600887', '伊利股份'),
  AiSimCandidate('sh510300', '沪深300ETF'),
  AiSimCandidate('sh588000', '科创50ETF'),
  AiSimCandidate('sz159915', '创业板ETF'),
  AiSimCandidate('sh518880', '黄金ETF'),
];

/// Market indices included in the AI prompt as a market backdrop.
const List<AiSimCandidate> aiSimIndexPool = <AiSimCandidate>[
  AiSimCandidate('sh000001', '上证指数'),
  AiSimCandidate('sz399001', '深证成指'),
  AiSimCandidate('sz399006', '创业板指'),
  AiSimCandidate('sh000300', '沪深300'),
];
