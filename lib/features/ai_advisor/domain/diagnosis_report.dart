import 'dart:convert';

/// Serializes [report] into the JSON stored in `ai_reports.content`.
String encodeDiagnosisReportContent(DiagnosisReport report) {
  return jsonEncode(<String, Object?>{
    'riskLevel': report.riskLevel,
    'riskScore': report.riskScore,
    'portfolioSummary': report.portfolioSummary,
    'newsImpacts': report.newsImpacts,
    'holdingAdvices': <Map<String, String>>[
      for (final advice in report.holdingAdvices)
        <String, String>{
          'symbol': advice.symbol,
          'name': advice.name,
          'action': advice.action,
          'reason': advice.reason,
        },
    ],
    'generatedAt': report.generatedAt.toIso8601String(),
    'modelUsed': report.modelUsed,
    if (report.rawContent != null) 'rawContent': report.rawContent,
  });
}

/// Actionable advice for a single holding produced by the LLM.
class HoldingAdvice {
  const HoldingAdvice({
    required this.symbol,
    required this.name,
    required this.action,
    required this.reason,
  });

  /// Market-prefixed symbol, e.g. `sh518880`.
  final String symbol;

  /// Security display name, e.g. `黄金ETF华安`.
  final String name;

  /// Suggested action, e.g. `继续持有`, `加仓`, `减仓`, `清仓`, `观望`.
  final String action;

  /// Rationale behind [action].
  final String reason;
}

/// Structured portfolio risk diagnosis returned by an LLM.
class DiagnosisReport {
  const DiagnosisReport({
    required this.riskLevel,
    required this.riskScore,
    required this.portfolioSummary,
    required this.newsImpacts,
    required this.holdingAdvices,
    required this.generatedAt,
    required this.modelUsed,
    this.rawContent,
  });

  /// Qualitative risk tier, e.g. `低风险` / `中等偏低` / `中等` / `中等偏高` /
  /// `高风险`. Degraded reports use `未知`.
  final String riskLevel;

  /// Risk score in `0..100` (higher means riskier). Degraded reports use `-1`.
  final int riskScore;

  /// Overall summary of the portfolio's risk and structure.
  final String portfolioSummary;

  /// How today's news affects the portfolio / market.
  final List<String> newsImpacts;

  /// Per-holding action advice.
  final List<HoldingAdvice> holdingAdvices;

  /// When this report was produced.
  final DateTime generatedAt;

  /// Model that produced this report.
  final String modelUsed;

  /// Original model output retained when parsing is degraded (or the error
  /// description when the request failed). `null` for a successfully parsed
  /// report.
  final String? rawContent;
}
