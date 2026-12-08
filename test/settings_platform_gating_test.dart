import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/parked_automotive.dart';
import 'package:hermes_android/core/settings/settings_browser.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/settings_fixture.dart';

void main() {
  testWidgets(
    'settings respect native and parked capabilities',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      SettingsFixture.platforms();
      final fixture = SettingsFixture(await SharedPreferences.getInstance());
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app());
      await tester.pumpAndSettle();
      final browser = tester.widget<SettingsBrowser>(
        find.byType(SettingsBrowser),
      );
      final ids = browser.items.map((e) => e.id).toSet();
      final android = defaultTargetPlatform == TargetPlatform.android;
      final desktop = {
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      }.contains(defaultTargetPlatform);
      // NextGen consolidates notifications (including push relay) under
      // ng.notifications and omits Classic UnifiedPush notifications.push.
      expect(ids.contains('notifications.push'), isFalse);
      expect(ids.contains('background'), android);
      expect(ids.contains('voice.reply'), !isParkedAutomotive);
      expect(ids.contains('voice.gateway'), !isParkedAutomotive);
      expect(ids.contains('ng.notifications'), !isParkedAutomotive);
      expect(ids.contains('desktop'), desktop);
      expect(ids.contains('shortcuts'), desktop);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );
}
