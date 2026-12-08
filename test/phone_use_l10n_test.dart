import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/phone_use_platform.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/phone_tool_requests.dart';
import 'package:hermes_android/nextgen/nextgen_l10n.dart';
import 'package:hermes_android/nextgen/ui/phone_use_remote_guide.dart';
import 'package:hermes_android/nextgen/ui/phone_use_settings.dart';

class _FakePhone extends PhoneUsePlatform {
  _FakePhone(this.current)
    : super(channel: const MethodChannel('test/phone-l10n'));

  PhoneUseStatus current;

  @override
  Future<PhoneUseStatus> status() async => current;

  @override
  Future<PhoneUseStatus> saveSettings(PhoneUseSettings settings) async =>
      current = PhoneUseStatus(
        supported: current.supported,
        settings: settings,
        supportedCategories: current.supportedCategories,
      );

  @override
  Future<List<Map<String, Object?>>> audit({int limit = 100}) async => const [];
}

Widget _localizedApp(Locale locale, Widget home) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (_, child) => NgLocalizationScope(child: child!),
  home: home,
);

void main() {
  const forbiddenSettingsLiterals = <String>[
    'Phone use',
    'Let Hermes use this phone',
    'How to set up phone use on a remote Hermes server',
    'On. New chats can use the categories below.',
    'Off. Hermes cannot use this phone.',
    'Android access',
    'ANDROID ACCESS',
    'Reset disclosures',
    'What Hermes may use',
    'WHAT HERMES MAY USE',
    'Activity',
    'ACTIVITY',
    'No phone actions yet.',
    'Allow without asking',
    'Accessibility service',
    'Notification access',
    'Calendar permission',
    'Contacts permission',
    'Location permission',
    'Read the screen',
    'Control the screen',
    'Open apps and links',
    'Calendar',
    'Contacts',
    'SMS and call drafts',
    'Alarms and timers',
    'Location',
    'Notifications',
    'Clipboard',
    'Open',
  ];

  const forbiddenDisclosureLiterals = <String>[
    'Accessibility access disclosure',
    'Not now',
    'Agree & continue',
    'How this data is used:',
  ];

  for (final code in ['de', 'ja']) {
    final locale = Locale(code);

    testWidgets(
      'PhoneUseSettingsPage and disclosure dialog render fully localised in $code with no English literals',
      (tester) async {
        addTearDown(() async {
          await tester.pumpWidget(
            _localizedApp(const Locale('en'), const SizedBox.shrink()),
          );
        });
        await tester.binding.setSurfaceSize(const Size(800, 3200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final phone = _FakePhone(
          const PhoneUseStatus(
            supported: true,
            settings: PhoneUseSettings(
              masterEnabled: true,
              enabled: {PhoneCategories.apps},
              disclosuresAccepted: {PhoneDisclosures.contacts},
            ),
          ),
        );
        final l10n = lookupAppLocalizations(locale);

        await tester.pumpWidget(
          _localizedApp(locale, PhoneUseSettingsPage(platform: phone)),
        );
        await tester.pumpAndSettle();

        expect(find.text(l10n.ng_phone_use_title), findsWidgets);
        expect(find.text(l10n.ng_phone_use_intro_heading), findsOneWidget);
        expect(find.text(l10n.ng_phone_use_remote_guide_link), findsOneWidget);
        expect(
          find.text(l10n.ng_phone_use_section_android_access.toUpperCase()),
          findsOneWidget,
        );
        expect(find.text(l10n.ng_phone_use_reset_disclosures), findsOneWidget);
        expect(
          find.text(l10n.ng_phone_use_section_categories.toUpperCase()),
          findsOneWidget,
        );
        expect(
          find.text(l10n.ng_phone_use_allow_without_asking),
          findsOneWidget,
        );
        expect(find.text(l10n.ng_phone_use_no_activity), findsOneWidget);

        for (final english in forbiddenSettingsLiterals) {
          expect(
            find.text(english),
            findsNothing,
            reason: 'English literal "$english" must not appear in $code',
          );
        }

        // Open accessibility disclosure dialog.
        await tester.tap(find.byKey(const ValueKey('phone-use-a11y')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const ValueKey('phone-use-disclosure-dialog-accessibility'),
          ),
          findsOneWidget,
        );
        expect(
          find.text(l10n.ng_phone_use_disclosure_accessibility_title),
          findsOneWidget,
        );
        expect(
          find.text(l10n.ng_phone_use_disclosure_usage_note),
          findsOneWidget,
        );
        expect(find.text(l10n.ng_phone_use_disclosure_not_now), findsOneWidget);
        expect(find.text(l10n.ng_phone_use_disclosure_agree), findsOneWidget);

        for (final english in forbiddenDisclosureLiterals) {
          expect(
            find.textContaining(english),
            findsNothing,
            reason:
                'English disclosure literal "$english" must not appear in $code',
          );
        }

        await tester.tap(
          find.byKey(const ValueKey('phone-use-disclosure-decline')),
        );
        await tester.pumpAndSettle();
      },
    );

    testWidgets('PhoneUseRemoteGuidePage chrome is localised in $code', (
      tester,
    ) async {
      addTearDown(() async {
        await tester.pumpWidget(
          _localizedApp(const Locale('en'), const SizedBox.shrink()),
        );
      });
      final l10n = lookupAppLocalizations(locale);
      await tester.pumpWidget(
        _localizedApp(locale, const PhoneUseRemoteGuidePage()),
      );
      await tester.pump();

      expect(find.text(l10n.ng_phone_use_remote_guide_title), findsOneWidget);
      expect(find.text('Remote server setup'), findsNothing);
      final btn = tester.widget<IconButton>(
        find.byKey(const ValueKey('phone-use-guide-github')),
      );
      expect(btn.tooltip, l10n.ng_phone_use_remote_guide_open_github);
      expect(btn.tooltip, isNot('Open on GitHub'));
    });

    test('PhoneToolRequestBroker.describe is localised in $code', () {
      final l10n = lookupAppLocalizations(locale);
      final tap = PhoneToolRequestBroker.describe('tap', const {
        'element_id': 'e3',
      }, l10n: l10n);
      expect(tap, contains('e3'));
      expect(tap, isNot(contains('Tap element')));

      final typed = PhoneToolRequestBroker.describe('type', const {
        'text': 'hello world',
      }, l10n: l10n);
      expect(typed, contains('11'));
      expect(typed, contains('hello world'));
      expect(typed, isNot(contains('Type 11 characters')));

      final sms = PhoneToolRequestBroker.describe('sms_draft', const {
        'to': '555',
        'body': 'hi',
      }, l10n: l10n);
      expect(sms, contains('555'));
      expect(sms, isNot(contains('you still press Send')));

      final alarms = PhoneToolRequestBroker.describe('alarm', const {
        'kind': 'show',
      }, l10n: l10n);
      expect(alarms, l10n.ng_phone_use_desc_show_alarms);
      expect(alarms, isNot('Show alarms'));

      final clip = PhoneToolRequestBroker.describe('clipboard_write', const {
        'text': 'abc',
      }, l10n: l10n);
      expect(clip, contains('3'));
      expect(clip, isNot(contains('Copy 3 characters')));
    });
  }
}
