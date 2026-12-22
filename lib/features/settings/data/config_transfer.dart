import 'dart:convert';

import '../../ai_advisor/data/llm_settings_repository.dart';
import '../../ai_advisor/domain/llm_provider_config.dart';
import '../../monitor/data/monitor_config_repository.dart';
import '../../monitor/domain/monitor_config.dart';
import '../../portfolio/domain/holding.dart';
import '../../skills/domain/analysis_skill.dart';

/// Error thrown when imported JSON cannot be parsed or applied.
class ConfigParseException implements Exception {
  const ConfigParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Parsed result of importing the 「监控与AI配置」 block.
class AppConfigImport {
  const AppConfigImport({
    required this.monitor,
    required this.ai,
    required this.skills,
    required this.activeSkillId,
    required this.frameworkOverride,
  });

  final MonitorConfig monitor;
  final LlmSettingsExport ai;
  final List<AnalysisSkill> skills;
  final String activeSkillId;
  final String frameworkOverride;
}

/// Parsed result of importing the 「全部配置」 backup block.
class FullBackupImport {
  const FullBackupImport({required this.appConfig, required this.holdings});

  final AppConfigImport appConfig;
  final List<Holding> holdings;
}

/// Serializes the two import/export blocks of the app:
///
/// 1. 监控与AI配置 — monitor thresholds, LLM provider settings (API keys
///    always included), installed analysis skills, active skill and the
///    framework override.
/// 2. 持仓数据 — the holdings list (export may select a subset).
///
/// Both blocks are versioned JSON documents; parsing is strict about the
/// format marker but tolerant of missing optional fields.
class ConfigTransfer {
  static const String appConfigFormat = 'ai-stock-monitor-app-config';
  static const String holdingsFormat = 'ai-stock-monitor-holdings';
  static const String fullBackupFormat = 'ai-stock-monitor-full-backup';
  static const int appConfigVersion = 1;
  static const int holdingsVersion = 1;
  static const int fullBackupVersion = 1;

  /// Builds the 「监控与AI配置」 JSON document.
  static String buildAppConfigJson({
    required MonitorConfig monitor,
    required LlmSettingsExport ai,
    required List<AnalysisSkill> skills,
    required String activeSkillId,
    required String frameworkOverride,
  }) {
    final document = _buildAppConfigDocument(
      monitor: monitor,
      ai: ai,
      skills: skills,
      activeSkillId: activeSkillId,
      frameworkOverride: frameworkOverride,
    );
    document['format'] = appConfigFormat;
    document['version'] = appConfigVersion;
    document['exportedAt'] = DateTime.now().toIso8601String();
    return const JsonEncoder.withIndent('  ').convert(document);
  }

  /// Builds the 「全部配置」 backup document (monitor + AI + skills + all
  /// holdings) for one-click full backup and restore.
  static String buildFullBackupJson({
    required MonitorConfig monitor,
    required LlmSettingsExport ai,
    required List<AnalysisSkill> skills,
    required String activeSkillId,
    required String frameworkOverride,
    required List<Holding> holdings,
  }) {
    final appConfig = _buildAppConfigDocument(
      monitor: monitor,
      ai: ai,
      skills: skills,
      activeSkillId: activeSkillId,
      frameworkOverride: frameworkOverride,
    );
    final document = <String, dynamic>{
      'format': fullBackupFormat,
      'version': fullBackupVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'appConfig': appConfig,
      'holdings': _buildHoldingRows(holdings),
    };
    return const JsonEncoder.withIndent('  ').convert(document);
  }

  static Map<String, dynamic> _buildAppConfigDocument({
    required MonitorConfig monitor,
    required LlmSettingsExport ai,
    required List<AnalysisSkill> skills,
    required String activeSkillId,
    required String frameworkOverride,
  }) {
    final document = <String, dynamic>{
      'monitor': <String, dynamic>{
        'intervalMinutes': monitor.intervalMinutes,
        'onlyTradingHours': monitor.onlyTradingHours,
        'rapidMoveThresholdPct': monitor.rapidMoveThresholdPct,
        'dailyMoveThresholdPct': monitor.dailyMoveThresholdPct,
        'takeProfitPct': monitor.takeProfitPct,
        'stopLossPct': monitor.stopLossPct,
      },
      'ai': <String, dynamic>{
        'activeProvider': ai.activeProvider.name,
        'customBaseUrl': ai.customBaseUrl,
        'customModelName': ai.customModelName,
        'apiKeys': ai.apiKeys,
      },
      'skills': <Map<String, dynamic>>[
        for (final skill in skills)
          <String, dynamic>{
            'id': skill.id,
            'name': skill.name,
            'source': skill.source.name,
            'author': skill.author,
            'description': skill.description,
            'content': skill.content,
            'originUrl': skill.originUrl,
            'createdAt': skill.createdAt.millisecondsSinceEpoch,
          },
      ],
      'activeSkillId': activeSkillId,
      'frameworkOverride': frameworkOverride,
    };
    return document;
  }

  static List<Map<String, dynamic>> _buildHoldingRows(List<Holding> holdings) {
    return <Map<String, dynamic>>[
      for (final holding in holdings)
        <String, dynamic>{
          'fullSymbol': holding.fullSymbol,
          'code': holding.code,
          'name': holding.name,
          'shares': holding.shares,
          'costPrice': holding.costPrice,
          'createdAt': holding.createdAt.millisecondsSinceEpoch,
        },
    ];
  }

  /// Parses and validates an imported 「监控与AI配置」 document.
  ///
  /// Throws [ConfigParseException] with a Chinese explanation on failure.
  static AppConfigImport parseAppConfigJson(String raw) {
    final document = _decodeDocument(raw);
    if (document['format'] != appConfigFormat) {
      throw const ConfigParseException(
        '这不是「监控与AI配置」的配置 JSON(格式标识不匹配)',
      );
    }
    return _parseAppConfigDocument(document);
  }

  /// Parses and validates an imported 「全部配置」 backup document.
  ///
  /// Throws [ConfigParseException] with a Chinese explanation on failure.
  static FullBackupImport parseFullBackupJson(String raw) {
    final document = _decodeDocument(raw);
    if (document['format'] != fullBackupFormat) {
      throw const ConfigParseException(
        '这不是「全部配置」的备份 JSON(格式标识不匹配)',
      );
    }
    final appConfigRaw = document['appConfig'];
    if (appConfigRaw is! Map) {
      throw const ConfigParseException('备份缺少 appConfig 配置块');
    }
    final appConfig = _parseAppConfigDocument(
      Map<String, dynamic>.from(appConfigRaw),
    );
    final holdings = _parseHoldingRows(document['holdings']);
    return FullBackupImport(appConfig: appConfig, holdings: holdings);
  }

  static AppConfigImport _parseAppConfigDocument(
    Map<String, dynamic> document,
  ) {
    final monitor = _parseMonitor(document['monitor']);
    final ai = _parseAi(document['ai']);
    final skills = _parseSkills(document['skills']);
    final activeSkillId = document['activeSkillId'] is String
        ? (document['activeSkillId'] as String).trim()
        : '';
    final frameworkOverride = document['frameworkOverride'] is String
        ? (document['frameworkOverride'] as String).trim()
        : '';

    return AppConfigImport(
      monitor: monitor,
      ai: ai,
      skills: skills,
      activeSkillId: activeSkillId,
      frameworkOverride: frameworkOverride,
    );
  }

  /// Builds the 「持仓数据」 JSON document for the given [holdings] subset.
  static String buildHoldingsJson(List<Holding> holdings) {
    final document = <String, dynamic>{
      'format': holdingsFormat,
      'version': holdingsVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'holdings': _buildHoldingRows(holdings),
    };
    return const JsonEncoder.withIndent('  ').convert(document);
  }

  /// Parses and validates an imported 「持仓数据」 document.
  ///
  /// Throws [ConfigParseException] with a Chinese explanation on failure.
  /// Invalid rows are skipped; an empty document is still valid.
  static List<Holding> parseHoldingsJson(String raw) {
    final document = _decodeDocument(raw);
    if (document['format'] != holdingsFormat) {
      throw const ConfigParseException(
        '这不是「持仓数据」的配置 JSON(格式标识不匹配)',
      );
    }
    return _parseHoldingRows(document['holdings']);
  }

  static Map<String, dynamic> _decodeDocument(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('not an object');
      }
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const ConfigParseException('JSON 格式错误,无法解析');
    }
  }

  static List<Holding> _parseHoldingRows(Object? rows) {
    if (rows is! List) {
      throw const ConfigParseException('持仓数据缺少 holdings 列表');
    }
    final holdings = <Holding>[];
    for (final row in rows) {
      final holding = _parseHolding(row);
      if (holding != null) {
        holdings.add(holding);
      }
    }
    return holdings;
  }

  static MonitorConfig _parseMonitor(Object? raw) {
    final defaults = const MonitorConfig();
    if (raw is! Map) {
      return defaults;
    }
    final map = Map<String, dynamic>.from(raw);
    final interval = _positiveInt(map['intervalMinutes']);
    final rapid = _positiveDouble(map['rapidMoveThresholdPct']);
    final daily = _positiveDouble(map['dailyMoveThresholdPct']);
    final takeProfit = _positiveDouble(map['takeProfitPct']);
    final stopLoss = _negativeDouble(map['stopLossPct']);
    final onlyTradingHours = map['onlyTradingHours'] is bool
        ? map['onlyTradingHours'] as bool
        : defaults.onlyTradingHours;
    return MonitorConfig(
      intervalMinutes:
          interval != null && MonitorConfigRepository.allowedIntervals.contains(interval)
          ? interval
          : defaults.intervalMinutes,
      onlyTradingHours: onlyTradingHours,
      rapidMoveThresholdPct: rapid ?? defaults.rapidMoveThresholdPct,
      dailyMoveThresholdPct: daily ?? defaults.dailyMoveThresholdPct,
      takeProfitPct: takeProfit ?? defaults.takeProfitPct,
      stopLossPct: stopLoss ?? defaults.stopLossPct,
    );
  }

  static LlmSettingsExport _parseAi(Object? raw) {
    var activeProvider = LlmProviderId.deepseek;
    var customBaseUrl = '';
    var customModelName = '';
    final apiKeys = <String, String>{};

    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      final activeRaw = map['activeProvider'];
      if (activeRaw is String) {
        final normalized = activeRaw.trim().toLowerCase();
        for (final id in LlmProviderId.values) {
          if (id.name == normalized) {
            activeProvider = id;
            break;
          }
        }
      }
      if (map['customBaseUrl'] is String) {
        customBaseUrl = (map['customBaseUrl'] as String).trim();
      }
      if (map['customModelName'] is String) {
        customModelName = (map['customModelName'] as String).trim();
      }
      final keysRaw = map['apiKeys'];
      if (keysRaw is Map) {
        for (final entry in keysRaw.entries) {
          if (entry.key is String && entry.value is String) {
            final value = (entry.value as String).trim();
            if (value.isNotEmpty) {
              apiKeys[(entry.key as String).trim().toLowerCase()] = value;
            }
          }
        }
      }
    }
    return LlmSettingsExport(
      activeProvider: activeProvider,
      customBaseUrl: customBaseUrl,
      customModelName: customModelName,
      apiKeys: apiKeys,
    );
  }

  static List<AnalysisSkill> _parseSkills(Object? raw) {
    if (raw is! List) {
      return const <AnalysisSkill>[];
    }
    final skills = <AnalysisSkill>[];
    for (final row in raw) {
      if (row is! Map) {
        continue;
      }
      final map = Map<String, dynamic>.from(row);
      final id = _stringOf(map['id']);
      final name = _stringOf(map['name']);
      final content = _stringOf(map['content']);
      if (id.isEmpty || name.isEmpty || content.isEmpty) {
        continue;
      }
      final sourceName = _stringOf(map['source']).toLowerCase();
      final source = AnalysisSkillSource.values.firstWhere(
        (source) => source.name == sourceName,
        orElse: () => AnalysisSkillSource.custom,
      );
      skills.add(
        AnalysisSkill(
          id: id,
          name: name,
          source: source,
          author: map['author'] is String ? (map['author'] as String).trim() : null,
          description: map['description'] is String
              ? (map['description'] as String).trim()
              : null,
          content: content,
          originUrl: map['originUrl'] is String
              ? (map['originUrl'] as String).trim()
              : null,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            _intOf(map['createdAt']) ?? DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    }
    return skills;
  }

  static Holding? _parseHolding(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final fullSymbol = _stringOf(map['fullSymbol']);
    final code = _stringOf(map['code']);
    final name = _stringOf(map['name']);
    if (fullSymbol.isEmpty || code.isEmpty || name.isEmpty) {
      return null;
    }
    final shares = _intOf(map['shares']);
    if (shares == null || shares <= 0) {
      return null;
    }
    double? costPrice;
    final costRaw = map['costPrice'];
    if (costRaw is num && costRaw.toDouble().isFinite) {
      costPrice = costRaw.toDouble();
    }
    return Holding(
      fullSymbol: fullSymbol,
      code: code,
      name: name,
      shares: shares,
      costPrice: costPrice != null && costPrice > 0 ? costPrice : null,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        _intOf(map['createdAt']) ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  static String _stringOf(Object? value) {
    if (value is String) {
      return value.trim();
    }
    return '';
  }

  static int? _intOf(Object? value) {
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim());
    }
    return null;
  }

  static double? _positiveDouble(Object? value) {
    final parsed = _doubleOf(value);
    if (parsed == null || parsed <= 0) {
      return null;
    }
    return parsed;
  }

  static double? _negativeDouble(Object? value) {
    final parsed = _doubleOf(value);
    if (parsed == null || parsed >= 0) {
      return null;
    }
    return parsed;
  }

  static int? _positiveInt(Object? value) {
    final parsed = _intOf(value);
    if (parsed == null || parsed <= 0) {
      return null;
    }
    return parsed;
  }

  static double? _doubleOf(Object? value) {
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed : null;
    }
    if (value is String) {
      final parsed = double.tryParse(value.trim());
      return parsed != null && parsed.isFinite ? parsed : null;
    }
    return null;
  }
}
