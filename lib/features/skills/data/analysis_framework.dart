import '../domain/analysis_skill.dart';

/// The built-in default analysis framework used when the user has not
/// generated an optimized framework override.
const String defaultAnalysisFramework =
    '你是一名严谨、客观的 A 股投资顾问与组合风控分析师,擅长结合持仓成本、'
    '技术位置与消息面评估风险。所有结论必须基于给定的真实数据,数据不足时'
    '明确说明局限,严禁编造行情数字、新闻或政策。请严格按照用户要求的 JSON '
    '结构输出,不要输出多余文字。';

/// Composes the AI system prompt from the framework and the active skill.
///
/// When [skill] is provided its methodology is appended as a section the
/// model must follow; the JSON output contract from the framework is kept.
String composeAnalysisSystemPrompt({
  required String framework,
  AnalysisSkill? skill,
}) {
  final buffer = StringBuffer(framework.trim());
  if (skill != null && skill.content.trim().isNotEmpty) {
    buffer.writeln();
    buffer.writeln();
    buffer.writeln('【本次分析必须遵循的技能方法论:${skill.name}】');
    buffer.write(skill.content.trim());
    buffer.writeln();
    buffer.writeln(
      '（以上方法论用于指导分析思路与评分口径;输出仍需严格遵循用户要求的'
      'JSON 结构,不要输出方法论之外的文字。）',
    );
  }
  return buffer.toString();
}
