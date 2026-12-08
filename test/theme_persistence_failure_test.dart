import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/theme_preference.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Model the legacy plugin's documented cache-before-platform-write behaviour.
class _ControlledPreferences extends Fake implements SharedPreferences {
  _ControlledPreferences(Map<String, Object> values)
    : cache = Map.of(values),
      durable = Map.of(values);

  final Map<String, Object> cache;
  final Map<String, Object> durable;
  final List<(String, Object?)> writes = [];
  Future<bool> Function(String key, Object? value)? onWrite;

  Future<bool> _set(String key, Object? value) async {
    writes.add((key, value));
    if (value == null) {
      cache.remove(key);
    } else {
      cache[key] = value;
    }
    final accepted = await (onWrite?.call(key, value) ?? Future.value(true));
    if (accepted) {
      if (value == null) {
        durable.remove(key);
      } else {
        durable[key] = value;
      }
    }
    return accepted;
  }

  @override
  Object? get(String key) => cache[key];
  @override
  Set<String> getKeys() => cache.keys.toSet();
  @override
  String? getString(String key) => cache[key] as String?;
  @override
  List<String>? getStringList(String key) => cache[key] as List<String>?;
  @override
  bool? getBool(String key) => cache[key] as bool?;
  @override
  double? getDouble(String key) => cache[key] as double?;
  @override
  int? getInt(String key) => cache[key] as int?;
  @override
  Future<bool> setString(String key, String value) => _set(key, value);
  @override
  Future<bool> setBool(String key, bool value) => _set(key, value);
  @override
  Future<bool> setInt(String key, int value) => _set(key, value);
  @override
  Future<bool> setDouble(String key, double value) => _set(key, value);
  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _set(key, value);
  @override
  Future<bool> remove(String key) => _set(key, null);
  @override
  Future<void> reload() async {
    cache
      ..clear()
      ..addAll(durable);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final throwsException in [false, true]) {
    test(
      'failed writes restore palette and mode cache: exception=$throwsException',
      () async {
        final prefs = _ControlledPreferences({
          'theme_palette': 'blue',
          'theme_mode': 'dark',
        });
        prefs.onWrite = (key, value) async {
          if (value == 'green' || value == 'light') {
            if (throwsException) throw StateError('Storage unavailable');
            return false;
          }
          return true;
        };
        final store = ThemePreferenceStore(prefs);
        await expectLater(
          store.savePalette(HermesPalette.green),
          throwsStateError,
        );
        expect(store.readPalette(), HermesPalette.blue);
        await expectLater(store.saveMode(ThemeMode.light), throwsStateError);
        expect(store.readMode(), ThemeMode.dark);
        await prefs.reload();
        expect(store.readPalette(), HermesPalette.blue);
        expect(store.readMode(), ThemeMode.dark);
        expect(prefs.cache, prefs.durable);
      },
    );
  }

  test(
    'rollback restores absent and malformed values even while storage stays unavailable',
    () async {
      for (final previous in <Object?>[
        null,
        true,
        42,
        1.5,
        <String>['old'],
        <Object>['old'],
        'unknown',
      ]) {
        final prefs = _ControlledPreferences({'theme_palette': ?previous});
        prefs.onWrite = (_, _) async => false;
        await expectLater(
          ThemePreferenceStore(prefs).savePalette(HermesPalette.pink),
          throwsStateError,
        );
        expect(prefs.get('theme_palette'), previous);
        expect(ThemePreferenceStore(prefs).readPalette(), HermesPalette.gold);
        await prefs.reload();
        expect(prefs.get('theme_palette'), previous);
      }
    },
  );

  test(
    'an older rejected selection cannot roll back a newer successful selection',
    () async {
      final prefs = _ControlledPreferences({'theme_palette': 'blue'});
      final held = Completer<bool>();
      prefs.onWrite = (_, value) =>
          value == 'purple' ? held.future : Future.value(true);
      final older = ThemePreferenceStore(
        prefs,
      ).savePalette(HermesPalette.purple);
      final rejected = expectLater(older, throwsStateError);
      final newer = ThemePreferenceStore(
        prefs,
      ).savePalette(HermesPalette.green);
      await Future<void>.delayed(Duration.zero);
      expect(prefs.writes, [('theme_palette', 'purple')]);
      held.complete(false);
      await rejected;
      await newer;
      expect(prefs.writes, [
        ('theme_palette', 'purple'),
        ('theme_palette', 'blue'),
        ('theme_palette', 'green'),
      ]);
      await prefs.reload();
      expect(ThemePreferenceStore(prefs).readPalette(), HermesPalette.green);

      prefs.onWrite = (_, value) async => value != 'red';
      await expectLater(
        ThemePreferenceStore(prefs).savePalette(HermesPalette.red),
        throwsStateError,
      );
      expect(ThemePreferenceStore(prefs).readPalette(), HermesPalette.green);
      await prefs.reload();
      expect(ThemePreferenceStore(prefs).readPalette(), HermesPalette.green);
    },
  );
}
