import 'package:shared_preferences/shared_preferences.dart';

/// Persistence for the global font scale. Override in tests with an
/// in-memory implementation to avoid touching `shared_preferences`.
class FontScaleRepository {
  /// Preference key holding the app font scale.
  static const String fontScaleKey = 'font_scale';

  /// Supported scale presets (small / standard / large / extra large).
  static const List<double> presets = <double>[0.85, 1.0, 1.15, 1.3];

  static const double defaultScale = 1.0;

  /// Loads the persisted scale, falling back to [defaultScale] when unset or
  /// out of range. Never throws.
  Future<double> loadScale() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.getDouble(fontScaleKey) ?? defaultScale;
      if (!value.isFinite || value <= 0 || value > 2) {
        return defaultScale;
      }
      return value;
    } catch (_) {
      return defaultScale;
    }
  }

  /// Persists [scale]. Never throws; storage failures keep the in-memory
  /// value effective for the current session.
  Future<void> saveScale(double scale) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(fontScaleKey, scale);
    } catch (_) {
      // Non-fatal: the new scale already applies for this session.
    }
  }
}
