import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/database/app_database.dart';
import '../domain/analysis_skill.dart';

/// Persists installed analysis skills (SQLite) and the active skill id
/// (shared preferences).
///
/// All platform channel calls are guarded like the rest of the app: failures
/// degrade to safe defaults instead of throwing.
class SkillRepository {
  SkillRepository(
    this._appDatabase, {
    Future<SharedPreferences> Function()? preferencesLoader,
  }) : _preferencesLoader = preferencesLoader ?? SharedPreferences.getInstance;

  static const String activeSkillIdKey = 'analysis_active_skill_id';
  static const String defaultFrameworkKey = 'analysis_framework_override';

  final AppDatabase _appDatabase;
  final Future<SharedPreferences> Function() _preferencesLoader;

  /// Returns all installed skills ordered by creation time (oldest first).
  Future<List<AnalysisSkill>> getAllSkills() async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.analysisSkillsTable,
      orderBy: 'created_at ASC, id ASC',
    );
    return rows.map(_skillFromRow).toList();
  }

  /// Inserts or replaces [skill].
  Future<void> upsertSkill(AnalysisSkill skill) async {
    final db = await _appDatabase.database;
    await db.insert(AppDatabase.analysisSkillsTable, <String, Object?>{
      'id': skill.id,
      'name': skill.name,
      'source': skill.source.name,
      'author': skill.author,
      'description': skill.description,
      'content': skill.content,
      'origin_url': skill.originUrl,
      'created_at': skill.createdAt.millisecondsSinceEpoch,
      'risk_level': skill.riskLevel,
      'review_summary': skill.reviewSummary,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Deletes the skill identified by [id].
  Future<void> deleteSkill(String id) async {
    final db = await _appDatabase.database;
    await db.delete(
      AppDatabase.analysisSkillsTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }

  /// Returns the skill identified by [id], or `null`.
  Future<AnalysisSkill?> getSkillById(String id) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      AppDatabase.analysisSkillsTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return _skillFromRow(rows.first);
  }

  /// Returns the id of the active skill (`''` means none active).
  Future<String> getActiveSkillId() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getString(activeSkillIdKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Sets the active skill id; pass `''` to deactivate.
  Future<void> setActiveSkillId(String id) async {
    try {
      final prefs = await _preferencesLoader();
      if (id.isEmpty) {
        await prefs.remove(activeSkillIdKey);
      } else {
        await prefs.setString(activeSkillIdKey, id);
      }
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  /// Returns the user's AI analysis framework override (`''` = use the
  /// built-in default framework).
  Future<String> getFrameworkOverride() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getString(defaultFrameworkKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Persists the user's AI analysis framework override; empty resets it.
  Future<void> setFrameworkOverride(String text) async {
    try {
      final prefs = await _preferencesLoader();
      final trimmed = text.trim();
      if (trimmed.isEmpty) {
        await prefs.remove(defaultFrameworkKey);
      } else {
        await prefs.setString(defaultFrameworkKey, trimmed);
      }
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  static AnalysisSkill _skillFromRow(Map<String, Object?> row) {
    return AnalysisSkill(
      id: row['id'] as String,
      name: row['name'] as String,
      source: AnalysisSkillSource.values.firstWhere(
        (source) => source.name == row['source'],
        orElse: () => AnalysisSkillSource.custom,
      ),
      author: row['author'] as String?,
      description: row['description'] as String?,
      content: row['content'] as String,
      originUrl: row['origin_url'] as String?,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as num).toInt(),
      ),
      riskLevel: row['risk_level'] as String?,
      reviewSummary: row['review_summary'] as String?,
    );
  }
}
