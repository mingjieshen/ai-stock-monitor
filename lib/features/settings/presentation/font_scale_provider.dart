import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/font_scale_repository.dart';

/// Repository for the global font scale. Override in tests with an
/// in-memory implementation.
final fontScaleRepositoryProvider = Provider<FontScaleRepository>((ref) {
  return FontScaleRepository();
});

/// Global font scale, persisted and applied app-wide through
/// `MaterialApp.builder` in `main.dart`.
class FontScaleNotifier extends AsyncNotifier<double> {
  @override
  Future<double> build() {
    return ref.watch(fontScaleRepositoryProvider).loadScale();
  }

  /// Persists [scale] and applies it immediately (the app root rebuilds on
  /// this provider).
  Future<void> setScale(double scale) async {
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(scale);
    try {
      await ref.read(fontScaleRepositoryProvider).saveScale(scale);
    } catch (_) {
      // Non-fatal: the new scale already applies for this session.
    }
  }
}

final fontScaleProvider = AsyncNotifierProvider<FontScaleNotifier, double>(
  FontScaleNotifier.new,
);
