import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    '5.5.10 has the exact identity and upgrades 5.5.9 (6071 family), 5.5.8 (6070 family), private full 60695, 5.5.7 (6069 family), 5.5.6 (60684 private full ARM64) and 5.5.5 (6066 stable channel family) and every split',
    () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(
        r'^version:\s*([^\s+]+)\+(\d+)\s*$',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(match, isNotNull);
      expect(match!.group(1), '5.5.10');
      final baseCode = int.parse(match.group(2)!);
      expect(baseCode, 6072);
      expect(baseCode, greaterThan(6071));
      expect(baseCode, greaterThan(6070));
      expect(baseCode, greaterThan(6069));
      expect(baseCode, greaterThan(6068));
      expect(baseCode, greaterThan(6066));
      // Published 5.5.7 used base 6069 (family 6069*) and previous private full
      // ARM64 used 60695; privately delivered production-signed 5.5.6 full
      // ARM64 used code 60684 (family 6068*), and published stable 5.5.5 used
      // base 6066 (family 6066*). Every official 5.5.10 split, private full
      // ARM64, Play and Automotive code must exceed all delivered floors.
      const previousReleaseFamilyMax = 60719; // Submitted 5.5.9 Play code.
      const previousPrivateFullFloor = 60695;
      const previousPublishedFamilyMax = 60699;
      const privateDeliveredFloor = 60684;
      const previousFamilyMax = 60689;
      const stableDeliveredFloor = 60669;
      final fullCandidateCode = baseCode * 10 + 4;
      final playBundleCode = baseCode * 10 + 9;
      final automotiveBundleCode = baseCode + 1000000000;
      expect(fullCandidateCode, 60724);
      expect(fullCandidateCode, greaterThan(previousReleaseFamilyMax));
      expect(playBundleCode, 60729);
      expect(automotiveBundleCode, 1000006072);
      expect(automotiveBundleCode, greaterThan(1000006071));
      expect(automotiveBundleCode, greaterThan(1000006070));
      expect(fullCandidateCode, greaterThan(previousPrivateFullFloor));
      expect(fullCandidateCode, greaterThan(previousPublishedFamilyMax));
      expect(fullCandidateCode, greaterThan(privateDeliveredFloor));
      expect(fullCandidateCode, greaterThan(previousFamilyMax));
      expect(fullCandidateCode, greaterThan(stableDeliveredFloor));
      expect(playBundleCode, greaterThan(fullCandidateCode));
      expect(automotiveBundleCode, greaterThan(1000006069));
      expect(automotiveBundleCode, greaterThan(1000006068));
      expect(automotiveBundleCode, greaterThan(1000006066));
      for (final abiCode in [1, 2, 3]) {
        final splitCode = baseCode * 10 + abiCode;
        expect(splitCode, greaterThan(previousReleaseFamilyMax));
        expect(splitCode, greaterThan(previousPrivateFullFloor));
        expect(splitCode, greaterThan(previousPublishedFamilyMax));
        expect(splitCode, greaterThan(privateDeliveredFloor));
        expect(splitCode, greaterThan(previousFamilyMax));
        expect(splitCode, greaterThan(stableDeliveredFloor));
      }
      expect(
        [
          for (final abiCode in [1, 2, 3]) baseCode * 10 + abiCode,
        ],
        [60721, 60722, 60723],
      );
    },
  );

  test('Gradle and CI enforce the accepted APK upgrade floor', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final releaseWorkflow = File(
      '.github/workflows/release.yml',
    ).readAsStringSync();
    final qualityWorkflow = File(
      '.github/workflows/pr-quality.yml',
    ).readAsStringSync();
    expect(gradle, contains('minimumInstalledVersionCode = 2127'));
    expect(
      gradle,
      contains('check(flutter.versionCode > minimumInstalledVersionCode)'),
    );
    // F-Droid ABI-split version-code scheme: base * 10 + abiCode.
    expect(
      gradle,
      contains('mapOf("armeabi-v7a" to 1, "arm64-v8a" to 2, "x86_64" to 3)'),
    );
    // Flutter 3.50.3's split-per-abi Gradle block sets each output's versionCode
    // to ABI_VERSION*1000+base, so AGP variant.versionCode is no longer the
    // pubspec base; derive the override from flutter.versionCode to keep the
    // F-Droid base*10+abiCode scheme (60711/60712/60713).
    expect(gradle, contains('flutter.versionCode * 10 + abiVersionCode'));
    expect(releaseWorkflow, contains("MINIMUM_INSTALLED_VERSION_CODE: '2127'"));
    expect(releaseWorkflow, contains("REQUIRED_BASE_VERSION_CODE: '6072'"));
    expect(releaseWorkflow, contains("ARM64_ABI_CODE: '2'"));
    expect(
      releaseWorkflow,
      contains('expected_code = base_code * 10 + abi_code'),
    );
    expect(
      releaseWorkflow,
      contains('Verify arm64 split APK effective versionCode'),
    );
    expect(releaseWorkflow, contains('GITHUB_REF_TYPE'));
    expect(releaseWorkflow, contains('Refuse an unsigned tagged release'));
    expect(releaseWorkflow, contains("env.HAS_RELEASE_KEYSTORE == 'true'"));
    expect(
      releaseWorkflow,
      contains(
        "EXPECTED_RELEASE_CERT_SHA256: '475baf431b16d050c8f658ac838783b273f7c10bba06ed1d16bb0a4239f592fb'",
      ),
    );
    expect(
      releaseWorkflow,
      contains(r'certificate SHA-256 digest:\s*([0-9a-fA-F]+)'),
    );
    expect(releaseWorkflow, contains('if certs != {expected_cert}:'));
    expect(qualityWorkflow, contains("MINIMUM_INSTALLED_VERSION_CODE: '2127'"));
    expect(qualityWorkflow, contains("REQUIRED_BASE_VERSION_CODE: '6072'"));
    expect(qualityWorkflow, contains('scripts.test_verify_release_apks'));
    expect(releaseWorkflow, contains('scripts.test_verify_play_bundle'));
    expect(releaseWorkflow, contains('--build-number=60729'));
    expect(
      releaseWorkflow,
      contains('flutter build appbundle --release --no-pub'),
    );
    expect(releaseWorkflow, contains('python3 scripts/verify_play_bundle.py'));
    expect(qualityWorkflow, contains('--dart-define=ARES_PLAY_BUILD=true'));
  });

  test('Desktop package and installer share the stable marketing version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final installer = File('windows/installer/ares.iss').readAsStringSync();
    expect(pubspec, contains('msix_version: 5.5.10.0'));
    expect(installer, contains('#define MyAppVersion "5.5.10"'));
  });

  test(
    'Apple bundles inherit the shared Flutter marketing and build identity',
    () {
      for (final path in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
        final plist = File(path).readAsStringSync();
        expect(plist, contains(r'$(FLUTTER_BUILD_NAME)'));
        expect(plist, contains(r'$(FLUTTER_BUILD_NUMBER)'));
      }
      final windows = File('windows/runner/Runner.rc').readAsStringSync();
      expect(
        windows,
        contains(
          'FLUTTER_VERSION_MAJOR,FLUTTER_VERSION_MINOR,FLUTTER_VERSION_PATCH,FLUTTER_VERSION_BUILD',
        ),
      );
    },
  );

  test(
    'Store notes cover base, splits, full ARM64, Play, Automotive and store rules',
    () {
      const directory = 'fastlane/metadata/android/en-US/changelogs';
      final notesBytes = File('$directory/6072.txt').readAsBytesSync();
      final notes = utf8.decode(notesBytes);
      expect(notes.trim(), isNotEmpty);
      expect(notes.runes.length, lessThanOrEqualTo(500));
      expect(notesBytes.length, lessThanOrEqualTo(500));
      expect(notes, isNot(contains('256')));
      for (final derivedCode in [
        60721,
        60722,
        60723,
        60724,
        60729,
        1000006072,
      ]) {
        expect(
          File('$directory/$derivedCode.txt').readAsBytesSync(),
          notesBytes,
        );
      }
      // 5.5.10 changes the icon on iPhone, iPad and Mac only. Phone stores
      // share one text; Mac and Windows notes differ because only Mac gets
      // the icon fix, and both desktop notes keep the 5.5.9 message box.
      List<int> store(String platform) => File(
        'docs/releases/5.5.10-store-notes/$platform.txt',
      ).readAsBytesSync();
      expect(store('play'), notesBytes);
      expect(utf8.decode(store('ios')), contains('thin outer line'));
      expect(utf8.decode(store('macos')), contains('thin outer line'));
      expect(utf8.decode(store('windows')), contains('current app icon'));
      expect(utf8.decode(store('play')), contains('current app icon'));
      final desktopNotes = utf8.decode(store('macos'));
      expect(desktopNotes, contains('menu bar or system tray'));
      expect(
        utf8.decode(store('windows')),
        contains('menu bar or system tray'),
      );
      expect(notes, isNot(contains('menu bar')));
      expect(store('ios').length, lessThanOrEqualTo(500));
      expect(store('macos').length, lessThanOrEqualTo(500));
      expect(store('windows').length, lessThanOrEqualTo(500));
      final forbidden = RegExp(
        r'\b(android|ios|iphone|ipad|macos|mac|windows|linux|google play|play store|app store|microsoft store|f-droid|fdroid|github|apple|google|microsoft)\b',
        caseSensitive: false,
      );
      expect(forbidden.hasMatch(notes), isFalse);
      // Historical 6045, 6046, 6047, 6048, 6049, 6050 and 6051 notes remain preserved.
      for (final oldCode in [
        6045,
        60451,
        60452,
        60453,
        60459,
        6046,
        60461,
        60462,
        60463,
        60464,
        60469,
        1000006046,
        6047,
        60471,
        60472,
        60473,
        60474,
        60479,
        1000006047,
        6048,
        60481,
        60482,
        60483,
        60484,
        60489,
        1000006048,
        6049,
        60491,
        60492,
        60493,
        60494,
        60499,
        1000006049,
        6050,
        60501,
        60502,
        60503,
        60504,
        60509,
        1000006050,
        6051,
        60511,
        60512,
        60513,
        60514,
        60519,
        1000006051,
        6052,
        60521,
        60522,
        60523,
        60524,
        60529,
        1000006052,
        6053,
        60531,
        60532,
        60533,
        60534,
        60539,
        1000006053,
        6054,
        60541,
        60542,
        60543,
        60544,
        60549,
        1000006054,
        6055,
        60551,
        60552,
        60553,
        60554,
        60559,
        1000006055,
        6056,
        60561,
        60562,
        60563,
        60564,
        60569,
        1000006056,
        6057,
        60571,
        60572,
        60573,
        60574,
        60579,
        1000006057,
        6058,
        60581,
        60582,
        60583,
        60584,
        60589,
        1000006058,
        6059,
        60591,
        60592,
        60593,
        60594,
        60599,
        1000006059,
        6060,
        60601,
        60602,
        60603,
        60604,
        60609,
        1000006060,
        6061,
        60611,
        60612,
        60613,
        60614,
        60619,
        1000006061,
        6062,
        60621,
        60622,
        60623,
        60624,
        60629,
        1000006062,
        6063,
        60631,
        60632,
        60633,
        60634,
        60639,
        1000006063,
        6064,
        60641,
        60642,
        60643,
        60644,
        60649,
        1000006064,
        6066,
        60661,
        60662,
        60663,
        60664,
        60669,
        1000006066,
        6067,
        60671,
        60672,
        60673,
        60674,
        60679,
        1000006067,
        6068,
        60681,
        60682,
        60683,
        60684,
        60689,
        1000006068,
        6069,
        60691,
        60692,
        60693,
        60694,
        60699,
        1000006069,
        6070,
        60701,
        60702,
        60703,
        60704,
        60709,
        1000006070,
        6071,
        60711,
        60712,
        60713,
        60714,
        60719,
        1000006071,
      ]) {
        expect(File('$directory/$oldCode.txt').existsSync(), isTrue);
      }
    },
  );

  test(
    'Pinned Core maintenance hashes match the reviewed scheduler successor',
    () {
      final manifest =
          jsonDecode(
                File(
                  'server/maintenance/source-manifest.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      expect(manifest['source'], 'fae0a6cf6effe42d34a2fd57746ce79f803e2bed');
      expect(
        manifest['payload_sha256'],
        'e275df31e5e88219fcecdc5a5b001da47e4b2c76534701bf61579d3dbe7a8572',
      );
      expect(
        manifest['runner_sha256'],
        'c20e1363497f711f0cef93f171eff9f8f8ab40a0e9c40ae662799074787f7612',
      );
    },
  );
}
