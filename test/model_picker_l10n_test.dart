// Every Model picker string exists, is translated and keeps its placeholders
// in every shipped catalogue, and the generated getters return those values
// (an ARB missing a key would silently fall back to English).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Map<String, dynamic> _arb(String tag) =>
    jsonDecode(File('lib/l10n/app_$tag.arb').readAsStringSync())
        as Map<String, dynamic>;

Set<String> _placeholders(String text) =>
    RegExp(r'\{(\w+)\}').allMatches(text).map((m) => m.group(1)!).toSet();

String _generated(AppLocalizations l, String key) => switch (key) {
  'model_picker_settings_title' => l.model_picker_settings_title,
  'model_picker_settings_subtitle' => l.model_picker_settings_subtitle,
  'model_picker_automatic' => l.model_picker_automatic,
  'model_picker_show' => l.model_picker_show,
  'model_picker_hide' => l.model_picker_hide,
  'model_picker_explain_confirmed' => l.model_picker_explain_confirmed,
  'model_picker_explain_unconfirmed' => l.model_picker_explain_unconfirmed,
  'model_picker_pinned_note' => l.model_picker_pinned_note,
  'model_picker_hint_configured' => l.model_picker_hint_configured,
  'model_picker_hint_custom' => l.model_picker_hint_custom,
  'model_picker_hint_current' => l.model_picker_hint_current,
  'model_picker_hint_local' => l.model_picker_hint_local,
  'model_picker_hint_routing' => l.model_picker_hint_routing,
  'model_picker_hint_unconfirmed' => l.model_picker_hint_unconfirmed,
  'model_picker_hint_not_signed_in' => l.model_picker_hint_not_signed_in,
  'model_picker_model_count' => l.model_picker_model_count(7),
  'model_picker_auto_shown' => l.model_picker_auto_shown,
  'model_picker_auto_hidden' => l.model_picker_auto_hidden,
  'model_picker_choose_models' => l.model_picker_choose_models,
  'model_picker_hidden_count' => l.model_picker_hidden_count(7),
  'model_picker_provider_hidden_note' => l.model_picker_provider_hidden_note,
  'model_picker_missing_title' => l.model_picker_missing_title,
  'model_picker_forget' => l.model_picker_forget,
  'model_picker_reset' => l.model_picker_reset,
  'model_picker_load_failed' => l.model_picker_load_failed('SENTINEL'),
  'model_picker_save_failed' => l.model_picker_save_failed,
  'model_picker_no_providers' => l.model_picker_no_providers,
  'model_picker_all_hidden' => l.model_picker_all_hidden,
  _ => throw ArgumentError(key),
};

void main() {
  final english = _arb('en');
  final keys = english.keys
      .where((k) => k.startsWith('model_picker_'))
      .toList();

  test('the key set is the one the getters cover', () {
    expect(keys, hasLength(28));
    for (final key in keys) {
      expect(
        () => _generated(lookupAppLocalizations(const Locale('en')), key),
        returnsNormally,
      );
    }
  });

  for (final locale in AppLocalizations.supportedLocales) {
    final tag = [
      locale.languageCode,
      if (locale.scriptCode != null) locale.scriptCode,
      if (locale.countryCode != null) locale.countryCode,
    ].join('_');
    test('$tag has every Model picker string', () {
      final arb = _arb(tag);
      final l = lookupAppLocalizations(locale);
      for (final key in keys) {
        final value = arb[key];
        expect(value, isA<String>(), reason: '$tag $key');
        expect((value as String).trim(), isNotEmpty, reason: '$tag $key');
        expect(
          _placeholders(value),
          _placeholders(english[key] as String),
          reason: '$tag $key',
        );
        if (tag != 'en') {
          expect(value, isNot(english[key]), reason: '$tag $key untranslated');
        }
        final expected = value
            .replaceAll('{count}', '7')
            .replaceAll('{error}', 'SENTINEL');
        expect(_generated(l, key), expected, reason: '$tag $key generated');
      }
    });
  }
}
