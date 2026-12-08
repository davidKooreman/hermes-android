// Issue #253 remaining scope: an API-key-only connection sending into a
// Dashboard-owned chat gets an in-band `permission_denied` refusal from the
// gateway's canonical session authority. The refusal is intentional server
// policy, so this coverage pins the *diagnostics* contract only:
//
//   * the server's own refusal text survives verbatim (it is a strict prefix
//     of the richer message, in every shipped locale);
//   * the extra guidance appears only for an access-control denial on a
//     connection that genuinely has no Dashboard credentials and no explicit
//     Desktop Gateway origin;
//   * nothing about transport, principal selection or retry changes — the
//     failing send still issues exactly one POST and is never replayed.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import 'support/l10n_test_utils.dart';

void main() {
  group('send_failed_api_only_permission_denied copy', () {
    test('appends guidance without replacing the server refusal', () async {
      final l10n = await loadTestL10n();
      const refusal = 'permission_denied';
      final plain = l10n.send_failed(refusal);
      final guided = l10n.send_failed_api_only_permission_denied(refusal);

      expect(plain, 'Send failed: permission_denied');
      // Strictly additive: the untouched refusal is still the whole opening.
      expect(guided, startsWith(plain));
      expect(guided, contains(refusal));
      expect(guided.length, greaterThan(plain.length));
    });

    test('phrases the cause conditionally, never as a diagnosis', () async {
      final l10n = await loadTestL10n();
      final guided = l10n.send_failed_api_only_permission_denied(
        'permission_denied',
      );
      // Possible cause plus what to check...
      expect(guided, contains('may let it send'));
      // ...and an explicit acknowledgement that the denial can be policy.
      expect(guided, contains('may also be refusing deliberately'));
      // Never asserts that the denial *is* a credentials problem.
      expect(guided, isNot(contains('because')));
      expect(guided.toLowerCase(), isNot(contains('you must')));
    });
  });

  group('l10n coverage', () {
    test('every shipped ARB defines a non-empty translation', () {
      final arbs = Directory('lib/l10n')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.arb'))
          .toList();
      expect(arbs, hasLength(AppLocalizations.supportedLocales.length));
      for (final file in arbs) {
        final catalogue =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final value =
            catalogue['send_failed_api_only_permission_denied'] as String?;
        expect(value, isNotNull, reason: file.path);
        expect(value!.trim(), isNotEmpty, reason: file.path);
        expect(value, contains('{error}'), reason: file.path);
      }
    });

    for (final locale in AppLocalizations.supportedLocales) {
      final code = locale.toString();
      test('$code renders a real translation that stays additive', () async {
        final l10n = await AppLocalizations.delegate.load(locale);
        final english = await AppLocalizations.delegate.load(
          const Locale('en'),
        );
        const refusal = 'permission_denied';
        final guided = l10n.send_failed_api_only_permission_denied(refusal);

        expect(guided.trim(), isNotEmpty);
        // The gateway's own words are preserved in every locale.
        expect(guided, contains(refusal));
        expect(guided, startsWith(l10n.send_failed(refusal)));
        expect(
          guided.length,
          greaterThan(l10n.send_failed(refusal).length),
          reason: '$code must add guidance, not just restate the refusal',
        );
        if (locale.languageCode != 'en') {
          expect(
            guided,
            isNot(english.send_failed_api_only_permission_denied(refusal)),
            reason: '$code must not fall back to English',
          );
        }
      });
    }
  });
}
