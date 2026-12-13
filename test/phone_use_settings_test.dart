import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/phone_use_platform.dart';
import 'package:hermes_android/core/widgets/markdown_file_preview.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/ui/phone_use_remote_guide.dart';
import 'package:hermes_android/nextgen/ui/phone_use_settings.dart';

const _launcher = MethodChannel('plugins.flutter.io/url_launcher');

class _FakePhone extends PhoneUsePlatform {
  _FakePhone(this.current) : super(channel: const MethodChannel('test/phone'));
  PhoneUseStatus current;
  final saved = <PhoneUseSettings>[];
  final opened = <String>[];

  @override
  Future<PhoneUseStatus> status() async => current;

  @override
  Future<PhoneUseStatus> saveSettings(PhoneUseSettings settings) async {
    saved.add(settings);
    return current = PhoneUseStatus(supported: true, settings: settings);
  }

  @override
  Future<List<Map<String, Object?>>> audit({int limit = 100}) async => [
    {
      'tool': 'phone_tap',
      'allowed': false,
      'result': 'password_field_blocked',
      'ts': 0,
    },
  ];

  @override
  Future<bool> openAccessibilitySettings() async {
    opened.add('a11y');
    return true;
  }
}

Future<void> _pump(WidgetTester tester, _FakePhone phone) async {
  await tester.binding.setSurfaceSize(const Size(800, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PhoneUseSettingsPage(platform: phone),
    ),
  );
  await tester.pumpAndSettle();
}

/// The guide's asset load is real I/O: poll outside fake async until it rendered.
Future<void> _waitForGuide(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(MarkdownFilePreview).evaluate().isNotEmpty) return;
  }
}

Finder _rich(String text) => find.textContaining(text, findRichText: true);

void main() {
  testWidgets(
    'master switch starts off and explains local vs remote next to it',
    (tester) async {
      final phone = _FakePhone(const PhoneUseStatus(supported: true));
      await _pump(tester, phone);
      final master = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('phone-use-master')),
      );
      expect(master.value, isFalse);
      expect(
        find.textContaining(
          'On-device Hermes: works as is, nothing to install.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('How to set up phone use on a remote Hermes server'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('phone-use-cat-screen_read')),
        findsNothing,
        reason: 'categories only when on',
      );
    },
  );

  testWidgets(
    'turning phone use on saves and reveals categories; allow-without-asking per category',
    (tester) async {
      final phone = _FakePhone(const PhoneUseStatus(supported: true));
      await _pump(tester, phone);
      await tester.tap(find.byKey(const ValueKey('phone-use-master')));
      await tester.pumpAndSettle();
      expect(phone.saved.single.masterEnabled, isTrue);
      expect(phone.saved.single.enabled, isEmpty);
      await tester.tap(find.byKey(const ValueKey('phone-use-cat-alarms')));
      await tester.pumpAndSettle();
      expect(phone.saved.last.enabled, {'alarms'});
      expect(
        find.byKey(const ValueKey('phone-use-allow-alarms')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('phone-use-allow-location')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('phone-use-allow-alarms')));
      await tester.pumpAndSettle();
      expect(phone.saved.last.allowWithoutAsking, {'alarms'});
      await tester.tap(find.byKey(const ValueKey('phone-use-a11y')));
      await tester.pumpAndSettle();
      expect(phone.opened, isEmpty, reason: 'disclosure must be shown first');
      expect(
        find.byKey(const ValueKey('phone-use-disclosure-dialog-accessibility')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('phone-use-disclosure-agree')),
      );
      await tester.pumpAndSettle();
      expect(phone.opened, ['a11y']);
      expect(phone.saved.last.disclosuresAccepted, {'accessibility'});
      expect(
        find.text('phone_tap'),
        findsOneWidget,
        reason: 'activity log is shown',
      );
    },
  );

  testWidgets('the remote link opens the bundled guide offline', (
    tester,
  ) async {
    final phone = _FakePhone(const PhoneUseStatus(supported: true));
    await _pump(tester, phone);
    await tester.tap(find.byKey(const ValueKey('phone-use-remote-guide-link')));
    await _waitForGuide(tester);
    expect(find.byType(PhoneUseRemoteGuidePage), findsOneWidget);
    final guide = find.byType(PhoneUseRemoteGuidePage);
    expect(
      find.descendant(
        of: guide,
        matching: _rich('How to set up phone use on a remote Hermes server'),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: guide,
        matching: _rich('hermes plugins enable ares_phone'),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: guide,
        matching: _rich('~/.hermes/plugins/ares_phone'),
      ),
      findsWidgets,
    );
  });

  testWidgets('Open on GitHub launches the guide URL externally', (
    tester,
  ) async {
    final launches = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_launcher, (call) async {
          launches.add(call);
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_launcher, null),
    );
    await tester.binding.setSurfaceSize(const Size(800, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PhoneUseRemoteGuidePage(),
      ),
    );
    await _waitForGuide(tester);
    expect(_rich('What you need'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('phone-use-guide-github')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final launch = launches.where((c) => c.method == 'launch').single;
    final args = Map<Object?, Object?>.from(launch.arguments as Map);
    expect(
      args['url'],
      'https://github.com/rusty4444/ares/blob/main/docs/phone-use-remote-setup.md',
    );
    expect(args['useWebView'], isFalse, reason: 'opened externally');
  });

  testWidgets('unsupported devices say so and show no switches', (
    tester,
  ) async {
    final phone = _FakePhone(PhoneUseStatus.unsupported);
    await _pump(tester, phone);
    expect(find.textContaining('not available on this device'), findsOneWidget);
    expect(find.byKey(const ValueKey('phone-use-master')), findsNothing);
    expect(
      find.text('How to set up phone use on a remote Hermes server'),
      findsOneWidget,
    );
  });

  testWidgets(
    'on iOS settings page shows only the six supported categories and no Accessibility or notification rows',
    (tester) async {
      const channel = MethodChannel('test/phone-ios-settings');
      var savedSettings = const PhoneUseSettings(masterEnabled: true);
      final requestedPermissions = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'getStatus':
                return <String, Object?>{
                  'supported': true,
                  'sdkInt': 0,
                  'screenshotSupported': false,
                  'accessibilityEnabled': false,
                  'notificationAccessEnabled': false,
                  'supported_categories': const [
                    'apps',
                    'calendar',
                    'contacts',
                    'messaging',
                    'location',
                    'clipboard',
                  ],
                  'settings': savedSettings.toMap(),
                  'permissions': const <String, bool>{
                    'calendar': false,
                    'contacts': false,
                    'location': false,
                    'locationFine': false,
                  },
                };
              case 'saveSettings':
                final args = Map<Object?, Object?>.from(call.arguments as Map);
                savedSettings = PhoneUseSettings.fromMap(args['settings']);
                return <String, Object?>{
                  'supported': true,
                  'supported_categories': const [
                    'apps',
                    'calendar',
                    'contacts',
                    'messaging',
                    'location',
                    'clipboard',
                  ],
                  'settings': savedSettings.toMap(),
                  'permissions': const <String, bool>{
                    'calendar': false,
                    'contacts': false,
                    'location': false,
                    'locationFine': false,
                  },
                };
              case 'readAudit':
                return const <Object?>[];
              case 'requestPermission':
                final args = Map<Object?, Object?>.from(call.arguments as Map);
                requestedPermissions.add(args['group'] as String);
                return true;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final platform = PhoneUsePlatform(channel: channel);
      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PhoneUseSettingsPage(platform: platform),
        ),
      );
      await tester.pumpAndSettle();

      for (final cat in PhoneCategories.iosSupportedSet) {
        expect(
          find.byKey(ValueKey('phone-use-cat-$cat')),
          findsOneWidget,
          reason: '$cat must be shown on iOS',
        );
      }
      for (final cat in const [
        PhoneCategories.screenRead,
        PhoneCategories.screenControl,
        PhoneCategories.alarms,
        PhoneCategories.notifications,
      ]) {
        expect(
          find.byKey(ValueKey('phone-use-cat-$cat')),
          findsNothing,
          reason: '$cat must be hidden on iOS',
        );
      }
      expect(find.byKey(const ValueKey('phone-use-a11y')), findsNothing);
      expect(
        find.byKey(const ValueKey('phone-use-notifications')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('phone-use-calendar')), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-use-contacts')), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-use-location')), findsOneWidget);

      // Disclosure dialog still gates permission requests on iOS.
      await tester.tap(find.byKey(const ValueKey('phone-use-calendar')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('phone-use-disclosure-dialog-calendar')),
        findsOneWidget,
      );
      expect(requestedPermissions, isEmpty);
      await tester.tap(
        find.byKey(const ValueKey('phone-use-disclosure-agree')),
      );
      await tester.pumpAndSettle();
      expect(requestedPermissions, ['calendar']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'the Google Play build shows no screen categories, no Accessibility row, and says so',
    (tester) async {
      const channel = MethodChannel('test/phone-play-settings');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getStatus') {
              return <String, Object?>{
                'supported': true,
                'supported_categories': PhoneCategories.playSupportedSet
                    .toList(),
                'accessibilityEnabled': false,
                'settings': const PhoneUseSettings(masterEnabled: true).toMap(),
                'permissions': const <String, bool>{},
              };
            }
            if (call.method == 'readAudit') return const <Object?>[];
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PhoneUseSettingsPage(
            platform: PhoneUsePlatform(channel: channel),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final cat in PhoneCategories.all) {
        expect(
          find.byKey(ValueKey('phone-use-cat-$cat')),
          PhoneCategories.playSupportedSet.contains(cat)
              ? findsOneWidget
              : findsNothing,
          reason: cat,
        );
      }
      expect(find.byKey(const ValueKey('phone-use-a11y')), findsNothing);
      expect(
        find.byKey(const ValueKey('phone-use-notifications')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('phone-use-play-note')), findsOneWidget);
      expect(
        find.text(
          'The Google Play version of Ares does not include reading or '
          'controlling the screen.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('read the screen'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'on Android settings page shows all ten categories and Accessibility row',
    (tester) async {
      const channel = MethodChannel('test/phone-android-settings');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getStatus') {
              return <String, Object?>{
                'supported': true,
                'settings': const PhoneUseSettings(masterEnabled: true).toMap(),
                'permissions': const <String, bool>{},
              };
            }
            if (call.method == 'readAudit') return const <Object?>[];
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final platform = PhoneUsePlatform(channel: channel);
      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PhoneUseSettingsPage(platform: platform),
        ),
      );
      await tester.pumpAndSettle();

      for (final cat in PhoneCategories.all) {
        expect(
          find.byKey(ValueKey('phone-use-cat-$cat')),
          findsOneWidget,
          reason: '$cat must be shown on Android',
        );
      }
      expect(find.byKey(const ValueKey('phone-use-a11y')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('phone-use-notifications')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('phone-use-play-note')), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
