import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/voice_locale.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('sttLocaleIdFromVoiceLocale', () {
    test('converts the stored dash form into the recognizer form', () {
      expect(sttLocaleIdFromVoiceLocale('es-ES'), 'es_ES');
      expect(sttLocaleIdFromVoiceLocale('pt-BR'), 'pt_BR');
    });

    test('leaves an already underscored locale untouched', () {
      expect(sttLocaleIdFromVoiceLocale('es_ES'), 'es_ES');
    });

    test('trims surrounding whitespace', () {
      expect(sttLocaleIdFromVoiceLocale('  es-ES '), 'es_ES');
    });

    test('returns null when no voice is selected', () {
      expect(sttLocaleIdFromVoiceLocale(null), isNull);
      expect(sttLocaleIdFromVoiceLocale(''), isNull);
      expect(sttLocaleIdFromVoiceLocale('   '), isNull);
    });
  });

  group('sttLocaleIdFromPreferences', () {
    test('reads the voice the user saved in Settings → Voice', () async {
      SharedPreferences.setMockInitialValues({'voice_locale': 'es-ES'});
      final prefs = await SharedPreferences.getInstance();
      expect(sttLocaleIdFromPreferences(prefs), 'es_ES');
    });

    test('returns null when Settings → Voice has no selection', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(sttLocaleIdFromPreferences(prefs), isNull);
    });
  });
}
