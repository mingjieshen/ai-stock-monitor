/// Where an installed analysis skill came from.
enum AnalysisSkillSource { builtin, github, custom }

/// A stock-analysis methodology ("skill") installed into the app.
///
/// The [content] is a Chinese prompt that is injected into the AI's system
/// prompt to steer the analysis methodology. Skills can come bundled with the
/// app ([AnalysisSkillSource.builtin]), be installed from GitHub's skill
/// marketplace ([AnalysisSkillSource.github]), or be produced locally by the
/// "optimize framework" flow ([AnalysisSkillSource.custom]).
class AnalysisSkill {
  const AnalysisSkill({
    required this.id,
    required this.name,
    required this.source,
    required this.content,
    this.author,
    this.description,
    this.originUrl,
    required this.createdAt,
    this.riskLevel,
    this.reviewSummary,
  });

  final String id;
  final String name;
  final AnalysisSkillSource source;
  final String? author;
  final String? description;

  /// The methodology prompt (Chinese) injected into AI analysis.
  final String content;

  /// Original URL (GitHub repo or skill file) when available.
  final String? originUrl;

  final DateTime createdAt;

  /// Pre-install review verdict (低/中/高); `null` for skills installed
  /// before the review feature existed (e.g. built-ins).
  final String? riskLevel;

  /// One-line summary of the pre-install review, shown in the installed list.
  final String? reviewSummary;

  AnalysisSkill copyWith({
    String? name,
    String? author,
    String? description,
    String? content,
    String? originUrl,
  }) {
    return AnalysisSkill(
      id: id,
      name: name ?? this.name,
      source: source,
      author: author ?? this.author,
      description: description ?? this.description,
      content: content ?? this.content,
      originUrl: originUrl ?? this.originUrl,
      createdAt: createdAt,
    );
  }
}
