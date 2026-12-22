import 'dart:convert';

/// Serializes [report] into the JSON stored in `stock_analysis_reports`.
String encodeStockAnalysisReport(StockDeepAnalysisReport report) {
  return jsonEncode(<String, Object?>{
    'symbol': report.symbol,
    'name': report.name,
    'factors': <Map<String, Object?>>[
      for (final factor in report.factors)
        <String, Object?>{
          'name': factor.name,
          'category': factor.category.name,
          'importance': factor.importance,
          'description': factor.description,
        },
    ],
    'factorAnalyses': <Map<String, Object?>>[
      for (final analysis in report.factorAnalyses)
        <String, Object?>{
          'factor': analysis.factor.name,
          'category': analysis.factor.category.name,
          'importance': analysis.factor.importance,
          'factorDescription': analysis.factor.description,
          'direction': analysis.direction,
          'evidence': analysis.evidence,
          'analysis': analysis.analysis,
        },
    ],
    'conclusion': report.conclusion,
    'riskScore': report.riskScore,
    'riskLevel': report.riskLevel,
    'actionAdvice': report.actionAdvice,
    'modelUsed': report.modelUsed,
    'skillName': report.skillName,
    'generatedAt': report.generatedAt.toIso8601String(),
  });
}

/// Rebuilds a [StockDeepAnalysisReport] from JSON written by
/// [encodeStockAnalysisReport]. Tolerates missing fields; returns `null`
/// only when the content is unreadable.
StockDeepAnalysisReport? decodeStockAnalysisReport(
  String content, {
  required String symbol,
  required String name,
}) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(decoded);
    final factors = <StockFactor>[];
    final factorsRaw = map['factors'];
    if (factorsRaw is List) {
      for (final raw in factorsRaw) {
        if (raw is! Map) {
          continue;
        }
        final item = Map<String, dynamic>.from(raw);
        factors.add(
          StockFactor(
            name: _text(item['name']),
            category: FactorCategory.parse(item['category']),
            importance: _intInRange(item['importance'], 1, 5, 3),
            description: _text(item['description']),
          ),
        );
      }
    }
    final byName = <String, StockFactor>{
      for (final factor in factors) factor.name: factor,
    };
    final analyses = <FactorAnalysis>[];
    final analysesRaw = map['factorAnalyses'];
    if (analysesRaw is List) {
      for (final raw in analysesRaw) {
        if (raw is! Map) {
          continue;
        }
        final item = Map<String, dynamic>.from(raw);
        final factorName = _text(item['factor']);
        final factor = byName[factorName] ??
            StockFactor(
              name: factorName.isEmpty ? '未知因素' : factorName,
              category: FactorCategory.parse(item['category']),
              importance: _intInRange(item['importance'], 1, 5, 3),
              description: _text(item['factorDescription']),
            );
        final evidence = <String>[
          for (final entry in (item['evidence'] as List? ?? const []))
            if (entry is String && entry.trim().isNotEmpty) entry.trim(),
        ];
        analyses.add(
          FactorAnalysis(
            factor: factor,
            evidence: evidence,
            analysis: _text(item['analysis']),
            direction: _text(item['direction']),
          ),
        );
      }
    }
    final generatedAt = DateTime.tryParse(_text(map['generatedAt'])) ??
        DateTime.now();
    return StockDeepAnalysisReport(
      symbol: symbol,
      name: name,
      factors: factors,
      factorAnalyses: analyses,
      conclusion: _text(map['conclusion']),
      riskScore: _intInRange(map['riskScore'], -1, 100, -1),
      riskLevel: _text(map['riskLevel']),
      actionAdvice: _text(map['actionAdvice']),
      modelUsed: _text(map['modelUsed']),
      skillName: _text(map['skillName']),
      generatedAt: generatedAt,
    );
  } catch (_) {
    return null;
  }
}

String _text(Object? value) {
  if (value is String) {
    return value.trim();
  }
  if (value is num || value is bool) {
    return value.toString();
  }
  return '';
}

int _intInRange(Object? raw, int min, int max, int fallback) {
  double? value;
  if (raw is num) {
    value = raw.toDouble();
  } else if (raw is String) {
    value = double.tryParse(raw.trim());
  }
  if (value == null || !value.isFinite) {
    return fallback;
  }
  final rounded = value.round();
  if (rounded < min) {
    return min;
  }
  if (rounded > max) {
    return max;
  }
  return rounded;
}

/// Factor categories used by the factor-screening phase.
enum FactorCategory {
  fundamental('基本面'),
  technical('技术面'),
  newsEvent('消息面'),
  policy('政策面'),
  capital('资金面'),
  sentiment('情绪面'),
  industry('行业面'),
  macro('宏观面'),
  other('其他');

  const FactorCategory(this.label);

  final String label;

  static FactorCategory parse(Object? raw) {
    if (raw is String) {
      final normalized = raw.trim().toLowerCase();
      for (final category in FactorCategory.values) {
        if (category.name == normalized ||
            category.label == raw.trim() ||
            category.label.contains(raw.trim()) ||
            raw.trim().contains(category.label)) {
          return category;
        }
      }
    }
    return FactorCategory.other;
  }
}

/// One factor that may influence the stock, identified in phase 1.
class StockFactor {
  const StockFactor({
    required this.name,
    required this.category,
    required this.importance,
    required this.description,
  });

  final String name;
  final FactorCategory category;

  /// Importance in `1..5` (5 = most important).
  final int importance;

  final String description;

  StockFactor copyWith({int? importance}) {
    return StockFactor(
      name: name,
      category: category,
      importance: importance ?? this.importance,
      description: description,
    );
  }
}

/// Deep analysis of one factor, produced in phase 2.
class FactorAnalysis {
  const FactorAnalysis({
    required this.factor,
    required this.evidence,
    required this.analysis,
    required this.direction,
  });

  final StockFactor factor;

  /// News/policy titles used as evidence.
  final List<String> evidence;

  /// The model's deep analysis text.
  final String analysis;

  /// Impact direction: `利好` / `利空` / `中性`.
  final String direction;
}

/// Complete two-phase deep analysis report for a single stock.
class StockDeepAnalysisReport {
  const StockDeepAnalysisReport({
    required this.symbol,
    required this.name,
    required this.factors,
    required this.factorAnalyses,
    required this.conclusion,
    required this.riskScore,
    required this.riskLevel,
    required this.actionAdvice,
    required this.modelUsed,
    required this.skillName,
    required this.generatedAt,
    this.rawContent,
  });

  final String symbol;
  final String name;

  /// Factors identified in phase 1.
  final List<StockFactor> factors;

  /// Per-factor deep analysis from phase 2.
  final List<FactorAnalysis> factorAnalyses;

  /// Overall synthesis of the stock's outlook.
  final String conclusion;

  /// Risk score `0..100` (higher = riskier); `-1` when unknown.
  final int riskScore;

  /// Qualitative risk tier, e.g. `高风险` / `中等` / `低风险` / `未知`.
  final String riskLevel;

  /// Suggested action, e.g. `继续持有` / `加仓` / `减仓` / `观望`.
  final String actionAdvice;

  final String modelUsed;

  /// Name of the analysis skill applied (empty when none).
  final String skillName;

  final DateTime generatedAt;

  /// Raw model output retained when parsing degraded; `null` when parsed.
  final String? rawContent;
}
