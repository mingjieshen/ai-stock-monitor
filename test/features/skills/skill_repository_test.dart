import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ai_stock_monitor/core/database/app_database.dart';
import 'package:ai_stock_monitor/features/skills/data/builtin_skills.dart';
import 'package:ai_stock_monitor/features/skills/data/skill_repository.dart';
import 'package:ai_stock_monitor/features/skills/domain/analysis_skill.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDatabase;
  late SkillRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    appDatabase = AppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    repository = SkillRepository(appDatabase);
  });

  tearDown(() async {
    await appDatabase.close();
  });

  AnalysisSkill sampleSkill({String id = 's1'}) {
    return AnalysisSkill(
      id: id,
      name: '测试技能',
      source: AnalysisSkillSource.github,
      author: 'owner',
      description: '描述',
      content: '# 方法论',
      originUrl: 'https://github.com/owner/repo',
      createdAt: DateTime(2026, 12, 18),
    );
  }

  test('upsert, query, delete skills', () async {
    await repository.upsertSkill(sampleSkill());
    final all = await repository.getAllSkills();
    expect(all, hasLength(1));
    expect(all.single.name, '测试技能');
    expect(all.single.source, AnalysisSkillSource.github);

    final fetched = await repository.getSkillById('s1');
    expect(fetched, isNotNull);
    expect(fetched!.originUrl, 'https://github.com/owner/repo');

    await repository.upsertSkill(
      sampleSkill().copyWith(name: '改名技能'),
    );
    final renamed = await repository.getSkillById('s1');
    expect(renamed!.name, '改名技能');

    await repository.deleteSkill('s1');
    expect(await repository.getAllSkills(), isEmpty);
  });

  test('review fields round-trip through the repository', () async {
    await repository.upsertSkill(
      AnalysisSkill(
        id: 's2',
        name: '待审查技能',
        source: AnalysisSkillSource.github,
        content: '方法论',
        createdAt: DateTime(2026, 12, 18),
        riskLevel: '高',
        reviewSummary: '包含提示词注入内容',
      ),
    );
    final fetched = await repository.getSkillById('s2');
    expect(fetched!.riskLevel, '高');
    expect(fetched.reviewSummary, '包含提示词注入内容');

    // Skills without review data (built-ins) keep null fields.
    await repository.upsertSkill(sampleSkill(id: 's3'));
    final plain = await repository.getSkillById('s3');
    expect(plain!.riskLevel, isNull);
    expect(plain.reviewSummary, isNull);
  });

  test('active skill id persists and clears', () async {
    expect(await repository.getActiveSkillId(), '');
    await repository.setActiveSkillId('s1');
    expect(await repository.getActiveSkillId(), 's1');
    await repository.setActiveSkillId('');
    expect(await repository.getActiveSkillId(), '');
  });

  test('framework override persists and resets', () async {
    expect(await repository.getFrameworkOverride(), '');
    await repository.setFrameworkOverride('  优化后的框架  ');
    expect(await repository.getFrameworkOverride(), '优化后的框架');
    await repository.setFrameworkOverride('');
    expect(await repository.getFrameworkOverride(), '');
  });

  test('built-in skills are well-formed', () {
    expect(builtinSkills, hasLength(3));
    for (final skill in builtinSkills) {
      expect(skill.id, startsWith('builtin-'));
      expect(skill.name, isNotEmpty);
      expect(skill.content, isNotEmpty);
      expect(skill.source, AnalysisSkillSource.builtin);
    }
  });
}
