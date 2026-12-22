import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Subscription / auto-review settings persisted in `shared_preferences`.
///
/// All reads/writes are guarded: failures degrade to safe defaults and never
/// throw (matching the other preference-backed repositories).
class SubscriptionRepository {
  SubscriptionRepository({
    Future<SharedPreferences> Function()? preferencesLoader,
  }) : _preferencesLoader = preferencesLoader ?? SharedPreferences.getInstance;

  static const String announceNotifyEnabledKey = 'sub_announce_enabled';
  static const String researchNotifyEnabledKey = 'sub_research_enabled';
  static const String announceCursorKey = 'sub_announce_cursor';
  static const String researchCursorKey = 'sub_research_cursor';
  static const String autoReviewEnabledKey = 'auto_review_enabled';
  static const String autoReviewTimeKey = 'auto_review_time';
  static const String lastAutoReviewDateKey = 'auto_review_last_date';
  static const String alertAiInsightEnabledKey = 'alert_ai_insight_enabled';
  static const String alertSpeechEnabledKey = 'alert_speech_enabled';

  final Future<SharedPreferences> Function() _preferencesLoader;

  Future<bool> isAnnounceNotifyEnabled() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getBool(announceNotifyEnabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setAnnounceNotifyEnabled(bool enabled) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setBool(announceNotifyEnabledKey, enabled);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  Future<bool> isResearchNotifyEnabled() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getBool(researchNotifyEnabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setResearchNotifyEnabled(bool enabled) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setBool(researchNotifyEnabledKey, enabled);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  /// Returns the latest announcement `notice_date` seen per 6-digit code.
  /// Whether AI insight notifications follow rapid-move alerts (default on;
  /// silently skipped when no API key is configured).
  Future<bool> isAlertAiInsightEnabled() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getBool(alertAiInsightEnabledKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setAlertAiInsightEnabled(bool enabled) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setBool(alertAiInsightEnabledKey, enabled);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  /// Whether alerts are read aloud via the system TTS engine (default off).
  Future<bool> isAlertSpeechEnabled() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getBool(alertSpeechEnabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setAlertSpeechEnabled(bool enabled) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setBool(alertSpeechEnabledKey, enabled);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  Future<Map<String, String>> getAnnounceCursor() => _readCursor(
        announceCursorKey,
      );

  /// Persists the latest announcement `notice_date` seen per 6-digit code.
  Future<void> setAnnounceCursor(Map<String, String> cursor) => _writeCursor(
        announceCursorKey,
        cursor,
      );

  /// Returns the latest research `publishDate` seen per 6-digit code.
  Future<Map<String, String>> getResearchCursor() => _readCursor(
        researchCursorKey,
      );

  /// Persists the latest research `publishDate` seen per 6-digit code.
  Future<void> setResearchCursor(Map<String, String> cursor) => _writeCursor(
        researchCursorKey,
        cursor,
      );

  Future<bool> isAutoReviewEnabled() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getBool(autoReviewEnabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setAutoReviewEnabled(bool enabled) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setBool(autoReviewEnabledKey, enabled);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  /// Returns the scheduled auto-review time as `HH:mm` (default `16:00`).
  Future<String> getAutoReviewTime() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getString(autoReviewTimeKey) ?? '16:00';
    } catch (_) {
      return '16:00';
    }
  }

  Future<void> setAutoReviewTime(String hhmm) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setString(autoReviewTimeKey, hhmm);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  /// Returns the last date (`yyyy-MM-dd`) an auto review ran, or `null`.
  Future<String?> getLastAutoReviewDate() async {
    try {
      final prefs = await _preferencesLoader();
      return prefs.getString(lastAutoReviewDateKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setLastAutoReviewDate(String yyyyMMdd) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setString(lastAutoReviewDateKey, yyyyMMdd);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }

  Future<Map<String, String>> _readCursor(String key) async {
    try {
      final prefs = await _preferencesLoader();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) {
        return <String, String>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return <String, String>{};
      }
      return <String, String>{
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            (entry.key as String): (entry.value as String),
      };
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<void> _writeCursor(String key, Map<String, String> cursor) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setString(key, jsonEncode(cursor));
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }
}
