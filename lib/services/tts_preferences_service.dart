import 'package:shared_preferences/shared_preferences.dart';

import '../models/tts_voice.dart';

enum PdfReadingMode {
  normal('Normal'),
  darkInverted('Dark'),
  warmSepia('Sepia');

  const PdfReadingMode(this.label);

  final String label;
}

/// Persists TTS playback preferences and PDF night reading mode locally.
class TtsPreferencesService {
  static const String _speedKey = 'tts_playback_speed_v1';
  static const String _voiceIdKey = 'tts_selected_voice_v1';
  static const String _readingModeKey = 'pdf_reading_mode_v1';

  static const List<double> supportedSpeeds = [
    0.75,
    0.85,
    1.0,
    1.25,
    1.5,
    2.0,
  ];

  Future<double> loadSpeed() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getDouble(_speedKey);
    if (saved != null && supportedSpeeds.contains(saved)) {
      return saved;
    }
    return 1.0;
  }

  Future<void> saveSpeed(double speed) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_speedKey, speed);
  }

  Future<String> loadSelectedVoiceId() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_voiceIdKey);
    if (saved != null && TtsVoiceCatalog.voices.any((v) => v.id == saved)) {
      return saved;
    }
    return TtsVoiceCatalog.defaultVoiceId;
  }

  Future<void> saveSelectedVoiceId(String voiceId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_voiceIdKey, voiceId);
  }

  Future<PdfReadingMode> loadReadingMode() async {
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString(_readingModeKey);
    if (savedName == null) return PdfReadingMode.normal;
    return PdfReadingMode.values.firstWhere(
      (m) => m.name == savedName,
      orElse: () => PdfReadingMode.normal,
    );
  }

  Future<void> saveReadingMode(PdfReadingMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_readingModeKey, mode.name);
  }
}
