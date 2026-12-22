import '../../ai_advisor/data/openai_compatible_client.dart';
import '../../ai_advisor/domain/llm_provider_config.dart';
import '../domain/kline_pattern_analyzer.dart';

/// Turns the local pattern-analysis facts into beginner-friendly language.
///
/// The AI path only *translates* the recognized findings — it is explicitly
/// told not to invent patterns or numbers. Without an API key (or on any
/// failure) a deterministic local template produces the summary instead.
class KlineAnalysisService {
  KlineAnalysisService({OpenAiCompatibleClient? client})
    : _client = client ?? OpenAiCompatibleClient();

  final OpenAiCompatibleClient _client;

  static const String _systemPrompt =
      '你是一名面向 A 股新手的 K 线科普老师。你的任务是把已经识别好的 K 线'
      '信号用大白话讲给完全不懂技术分析的新手听。严格基于给定的事实,不得'
      '编造任何未给出的形态、指标或数字。';

  /// Builds the AI prompt from the local analysis facts. Pure and
  /// deterministic.
  static String buildAiPrompt({
    required String name,
    required String code,
    required KlineAnalysisResult result,
    required String todayLine,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('请把下面这只股票的 K 线分析结果,翻译成给 A 股新手看的白话解读。');
    buffer.writeln();
    buffer.writeln('【股票】$name($code)');
    buffer.writeln('【今日 K 线】$todayLine');
    buffer.writeln();
    buffer.writeln('【本地识别到的事实(只能基于这些,不要编造)】');
    if (result.findings.isEmpty) {
      buffer.writeln('(未识别到明显的经典形态或指标信号)');
    } else {
      for (var i = 0; i < result.findings.length; i++) {
        final finding = result.findings[i];
        buffer.writeln(
          '${i + 1}. [${finding.categoryLabel}]${finding.name}'
          '(方向:${finding.directionLabel}):${finding.meaning}',
        );
      }
    }
    buffer.writeln();
    buffer.writeln('【均线与参考位】');
    buffer.writeln(
      'MA5=${_fmt(result.ma5)} · MA10=${_fmt(result.ma10)} · '
      'MA20=${_fmt(result.ma20)} · MA60=${_fmt(result.ma60)};'
      '近20日压力位 ${_fmt(result.resistance20d)}、支撑位 ${_fmt(result.support20d)};'
      '今日成交量约为近5日均量的 ${_fmt(result.volumeRatio)} 倍;'
      '收盘价${result.aboveMa20 == true ? '位于' : result.aboveMa20 == false ? '低于' : '相对'}20日均线'
      '${result.aboveMa20 == null ? '(数据不足)' : ''}。',
    );
    buffer.writeln();
    buffer.writeln('【输出要求】');
    buffer.writeln('用不超过 350 字,按下面结构输出(纯文本,不要用 Markdown 标题):');
    buffer.writeln(
      '① 今天这根K线:一句话说清它是什么、多空谁占上风;',
    );
    buffer.writeln(
      '② 关键信号:挑最重要的 2-3 条发现,每条用一句大白话解释它意味着什么;',
    );
    buffer.writeln(
      '③ 均线与量能:用一句话讲清趋势位置和量能是否配合;',
    );
    buffer.writeln(
      '④ 新手提示:3 条注意点(必须包含"形态是概率不是保证、'
      '要等后续K线确认"和"注意仓位与止损");',
    );
    buffer.writeln('语言通俗、不堆术语;涉及术语时顺带用括号解释一句。');
    return buffer.toString();
  }

  /// Asks the LLM to translate the findings. Returns `null` on any failure;
  /// never throws.
  Future<String?> explainWithAi({
    required LlmProviderConfig provider,
    required String apiKey,
    required String name,
    required String code,
    required KlineAnalysisResult result,
    required String todayLine,
  }) async {
    final response = await _client.chatCompletion(
      provider: provider,
      apiKey: apiKey,
      systemPrompt: _systemPrompt,
      userPrompt: buildAiPrompt(
        name: name,
        code: code,
        result: result,
        todayLine: todayLine,
      ),
      temperature: 0.5,
    );
    final content = response.content;
    if (response.errorDescription != null ||
        content == null ||
        content.trim().isEmpty) {
      return null;
    }
    var text = content
        .replaceAll('\uFEFF', '')
        .replaceAll(RegExp(r'```[a-zA-Z]*'), '')
        .replaceAll('```', '')
        .trim();
    text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    if (text.isEmpty) {
      return null;
    }
    if (text.length > 1200) {
      text = '${text.substring(0, 1200)}…';
    }
    return text;
  }

  /// Offline template summary built directly from the findings.
  static String buildLocalSummary({
    required KlineAnalysisResult result,
    required String todayLine,
  }) {
    final buffer = StringBuffer();
    buffer.writeln(todayLine);
    buffer.writeln();
    if (result.findings.isEmpty) {
      buffer.writeln(
        '最近没有识别出特别典型的 K 线形态或指标信号,走势比较平淡。'
        '这种时候多看少动,等方向明朗再操作也不迟。',
      );
    } else {
      for (final finding in result.findings) {
        buffer.writeln('· ${finding.name}:${finding.plainTalk}');
      }
    }
    buffer.writeln();
    buffer.writeln('新手提示:');
    buffer.writeln('1. K 线形态是概率,不是保证,教科书也说要等后续 K 线确认;');
    buffer.writeln('2. 别只看单根 K 线,结合均线趋势和成交量一起看;');
    buffer.writeln('3. 控制仓位、设好止损,先保住本金再谈盈利。');
    return buffer.toString();
  }

  static String _fmt(double? value) {
    if (value == null || !value.isFinite) {
      return '--';
    }
    return value.toStringAsFixed(2);
  }
}
