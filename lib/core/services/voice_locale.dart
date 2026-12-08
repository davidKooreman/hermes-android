/// Speech-recognition locale derived from the voice the user picked in
/// Settings → Voice.
///
/// Both composers ask the platform recognizer for a language. Classic reads
/// the saved pair once while it initialises its voice engine; NextGen reads it
/// on demand. Keeping the derivation in one place stops the two interfaces
/// from drifting apart, which is how NextGen ended up starting dictation
/// without any locale and falling back to the device language.
library;

import 'package:shared_preferences/shared_preferences.dart';

/// Converts a stored voice locale (`es-ES`) into the identifier the speech
/// plugin expects (`es_ES`). Returns null when no voice is selected, which
/// leaves the recognizer on its own default.
String? sttLocaleIdFromVoiceLocale(String? voiceLocale) {
  final locale = voiceLocale?.trim();
  if (locale == null || locale.isEmpty) return null;
  return locale.replaceAll('-', '_');
}

/// [sttLocaleIdFromVoiceLocale] for the currently selected voice.
String? sttLocaleIdFromPreferences(SharedPreferences prefs) =>
    sttLocaleIdFromVoiceLocale(prefs.getString('voice_locale'));
