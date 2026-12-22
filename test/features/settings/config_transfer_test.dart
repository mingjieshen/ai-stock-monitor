import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/ai_advisor/data/llm_settings_repository.dart';
import 'package:ai_stock_monitor/features/ai_advisor/domain/llm_provider_config.dart';
import 'package:ai_stock_monitor/features/monitor/domain/monitor_config.dart';
import 'package:ai_stock_monitor/features/portfolio/domain/holding.dart';
import 'package:ai_stock_monitor/features/settings/data/config_transfer.dart';
import 'package:ai_stock_monitor/features/skills/domain/analysis_skill.dart';

void main() {
  const monitor = MonitorConfig(
    intervalMinutes: 5,
    onlyTradingHours: false,
    rapidMoveThresholdPct: 2.5,
    dailyMoveThresholdPct: 5.0,
    takeProfitPct: 20.0,
    stopLossPct: -10.0,
  );
  const ai = LlmSettingsExport(
    activeProvider: LlmProviderId.qwen,
    customBaseUrl: 'https://example.com/v1',
    customModelName: 'custom-model',
    apiKeys: <String, String>{
      'deepseek': 'sk-deepseek-key',
      'qwen': 'sk-qwen-key',
    },
  );
  final skills = <AnalysisSkill>[
    AnalysisSkill(
      id: 'builtin-tech-message',
      name: 'A股技术面+消息面综合诊断',
      source: AnalysisSkillSource.builtin,
      author: '参考',
      description: 'desc',
      content: '【分析框架】...',
      originUrl: 'https://github.com/example/skill',
      createdAt: DateTime(2026, 12, 18),
    ),
  ];
  final holdings = <Holding>[
    Holding(
      fullSymbol: 'sh518880',
      code: '518880',
      name: '黄金ETF华安',
      shares: 1000,
      costPrice: 7.2,
      createdAt: DateTime(2026, 12, 1),
    ),
    Holding(
      fullSymbol: 'sz000001',
      code: '000001',
      name: '平安银行',
      shares: 500,
      createdAt: DateTime(2026, 12, 2),
    ),
  ];

  group('ConfigTransfer 监控与AI配置块', () {
    test('round-trips monitor + AI settings (API keys included)', () {
      final json = ConfigTransfer.buildAppConfigJson(
        monitor: monitor,
        ai: ai,
        skills: skills,
        activeSkillId: 'builtin-tech-message',
        frameworkOverride: '自定义框架内容',
      );
      expect(json, contains(ConfigTransfer.appConfigFormat));
      expect(json, contains('sk-deepseek-key'));
      expect(json, contains('sk-qwen-key'));

      final parsed = ConfigTransfer.parseAppConfigJson(json);
      expect(parsed.monitor.intervalMinutes, 5);
      expect(parsed.monitor.onlyTradingHours, isFalse);
      expect(parsed.monitor.rapidMoveThresholdPct, 2.5);
      expect(parsed.monitor.takeProfitPct, 20.0);
      expect(parsed.monitor.stopLossPct, -10.0);
      expect(parsed.ai.activeProvider, LlmProviderId.qwen);
      expect(parsed.ai.customBaseUrl, 'https://example.com/v1');
      expect(parsed.ai.customModelName, 'custom-model');
      expect(parsed.ai.apiKeys['deepseek'], 'sk-deepseek-key');
      expect(parsed.ai.apiKeys['qwen'], 'sk-qwen-key');
      expect(parsed.skills, hasLength(1));
      expect(parsed.skills.single.id, 'builtin-tech-message');
      expect(parsed.skills.single.content, '【分析框架】...');
      expect(parsed.skills.single.originUrl, 'https://github.com/example/skill');
      expect(parsed.activeSkillId, 'builtin-tech-message');
      expect(parsed.frameworkOverride, '自定义框架内容');
    });

    test('parses minimal documents with safe defaults', () {
      final parsed = ConfigTransfer.parseAppConfigJson(
        '{"format": "${ConfigTransfer.appConfigFormat}", "version": 1}',
      );
      expect(parsed.monitor.intervalMinutes, 15);
      expect(parsed.monitor.onlyTradingHours, isTrue);
      expect(parsed.ai.activeProvider, LlmProviderId.deepseek);
      expect(parsed.ai.apiKeys, isEmpty);
      expect(parsed.skills, isEmpty);
      expect(parsed.activeSkillId, '');
      expect(parsed.frameworkOverride, '');
    });

    test('rejects invalid interval but keeps valid fields', () {
      final parsed = ConfigTransfer.parseAppConfigJson(
        '{"format": "${ConfigTransfer.appConfigFormat}", "monitor": '
        '{"intervalMinutes": 7, "takeProfitPct": 30}}',
      );
      expect(parsed.monitor.intervalMinutes, 15, reason: '非法间隔回退默认');
      expect(parsed.monitor.takeProfitPct, 30);
    });

    test('throws ConfigParseException on bad JSON or wrong format', () {
      expect(
        () => ConfigTransfer.parseAppConfigJson('not json'),
        throwsA(isA<ConfigParseException>()),
      );
      expect(
        () => ConfigTransfer.parseAppConfigJson('{"format": "other"}'),
        throwsA(
          isA<ConfigParseException>().having(
            (error) => error.message,
            'message',
            contains('格式标识不匹配'),
          ),
        ),
      );
    });

    test('import skips skills with missing required fields', () {
      final parsed = ConfigTransfer.parseAppConfigJson(
        '{"format": "${ConfigTransfer.appConfigFormat}", "skills": ['
        '{"id": "", "name": "x", "content": "y"},'
        '{"id": "ok", "name": "有效", "content": "内容"}]}',
      );
      expect(parsed.skills, hasLength(1));
      expect(parsed.skills.single.id, 'ok');
    });
  });

  group('ConfigTransfer 全部配置备份块', () {
    test('round-trips app config + all holdings in one document', () {
      final json = ConfigTransfer.buildFullBackupJson(
        monitor: monitor,
        ai: ai,
        skills: skills,
        activeSkillId: 'builtin-tech-message',
        frameworkOverride: '',
        holdings: holdings,
      );
      expect(json, contains(ConfigTransfer.fullBackupFormat));
      expect(json, contains('sk-deepseek-key'));

      final parsed = ConfigTransfer.parseFullBackupJson(json);
      expect(parsed.appConfig.monitor.intervalMinutes, 5);
      expect(parsed.appConfig.ai.apiKeys['qwen'], 'sk-qwen-key');
      expect(parsed.appConfig.skills, hasLength(1));
      expect(parsed.appConfig.activeSkillId, 'builtin-tech-message');
      expect(parsed.holdings, hasLength(2));
      expect(parsed.holdings.first.fullSymbol, 'sh518880');
      expect(parsed.holdings.last.costPrice, isNull);
    });

    test('throws ConfigParseException on wrong format or missing appConfig', () {
      expect(
        () => ConfigTransfer.parseFullBackupJson('{"format": "other"}'),
        throwsA(isA<ConfigParseException>()),
      );
      expect(
        () => ConfigTransfer.parseFullBackupJson(
          '{"format": "${ConfigTransfer.fullBackupFormat}"}',
        ),
        throwsA(
          isA<ConfigParseException>().having(
            (error) => error.message,
            'message',
            contains('appConfig'),
          ),
        ),
      );
    });
  });

  group('ConfigTransfer 持仓数据块', () {
    test('round-trips selected holdings', () {
      final json = ConfigTransfer.buildHoldingsJson(holdings);
      expect(json, contains(ConfigTransfer.holdingsFormat));
      final parsed = ConfigTransfer.parseHoldingsJson(json);
      expect(parsed, hasLength(2));
      expect(parsed.first.fullSymbol, 'sh518880');
      expect(parsed.first.shares, 1000);
      expect(parsed.first.costPrice, 7.2);
      expect(parsed.last.costPrice, isNull);
      expect(parsed.last.createdAt, DateTime(2026, 12, 2));
    });

    test('skips invalid rows but keeps valid ones', () {
      final parsed = ConfigTransfer.parseHoldingsJson(
        '{"format": "${ConfigTransfer.holdingsFormat}", "holdings": ['
        '{"fullSymbol": "sh518880", "code": "518880", "name": "黄金ETF华安", "shares": 100},'
        '{"fullSymbol": "bad", "code": "", "name": "", "shares": 0}]}',
      );
      expect(parsed, hasLength(1));
      expect(parsed.single.shares, 100);
    });

    test('throws ConfigParseException on missing list or wrong format', () {
      expect(
        () => ConfigTransfer.parseHoldingsJson(
          '{"format": "${ConfigTransfer.holdingsFormat}"}',
        ),
        throwsA(
          isA<ConfigParseException>().having(
            (error) => error.message,
            'message',
            contains('holdings'),
          ),
        ),
      );
      expect(
        () => ConfigTransfer.parseHoldingsJson('{"format": "app-config"}'),
        throwsA(isA<ConfigParseException>()),
      );
    });
  });
}
