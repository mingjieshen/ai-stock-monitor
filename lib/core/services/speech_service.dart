import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Thin wrapper around the system text-to-speech engine (flutter_tts).
///
/// Every call is guarded: platforms without a TTS engine (or background
/// isolates where the plugin is unavailable) degrade to a silent no-op, so
/// speech can never crash the app or block alerts.
class SpeechService {
  SpeechService({FlutterTts? tts}) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;

  bool _ready = false;

  /// Whether speech is currently playing, driven by the TTS engine's
  /// start/completion/cancel handlers. UI buttons listen to this to offer
  /// a stop action while a report is being read aloud.
  final ValueNotifier<bool> speaking = ValueNotifier<bool>(false);

  Future<void> _ensureReady() async {
    if (_ready) {
      return;
    }
    try {
      await _tts.setLanguage('zh-CN');
      await _tts.setSpeechRate(0.5);
      await _tts.setVolume(1.0);
      _bindHandlers();
      _ready = true;
    } catch (_) {
      // TTS unavailable; speaking will stay a no-op.
    }
  }

  void _bindHandlers() {
    try {
      _tts.setStartHandler(() => speaking.value = true);
      _tts.setCompletionHandler(() => speaking.value = false);
      _tts.setCancelHandler(() => speaking.value = false);
      _tts.setErrorHandler((_) => speaking.value = false);
    } catch (_) {
      // Handlers are best-effort; the stop() path also resets the flag.
    }
  }

  /// Speaks [text] in Chinese, replacing any ongoing speech.
  ///
  /// Returns `true` when the speech was handed to the TTS engine. Never
  /// throws.
  Future<bool> speak(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    try {
      await _ensureReady();
      await _tts.stop();
      await _tts.speak(trimmed);
      return true;
    } catch (_) {
      // TTS is best-effort.
      return false;
    }
  }

  /// Stops ongoing speech. Never throws.
  Future<void> stop() async {
    try {
      await _tts.stop();
    } catch (_) {
      // Ignore.
    }
    speaking.value = false;
  }
}
