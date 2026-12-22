import 'package:shared_preferences/shared_preferences.dart';

/// Persists the on/off switch for the AI-managed paper-trading account.
///
/// Stored in `shared_preferences` like the other user toggles. Reads call
/// `reload()` first so the background-service isolate (which keeps its own
/// in-memory preferences cache) always sees the value the UI just wrote.
/// Every call is guarded: failures degrade to the safe default (`false`) and
/// never throw.
class AiSimSettingsRepository {
  AiSimSettingsRepository({
    Future<SharedPreferences> Function()? preferencesLoader,
  }) : _preferencesLoader = preferencesLoader ?? SharedPreferences.getInstance;

  static const String enabledKey = 'ai_sim_enabled';

  final Future<SharedPreferences> Function() _preferencesLoader;

  Future<bool> isEnabled() async {
    try {
      final prefs = await _preferencesLoader();
      try {
        await prefs.reload();
      } catch (_) {
        // Keep the cached values when reload is unavailable.
      }
      return prefs.getBool(enabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    try {
      final prefs = await _preferencesLoader();
      await prefs.setBool(enabledKey, enabled);
    } catch (_) {
      // Storage unavailable; ignore.
    }
  }
}
