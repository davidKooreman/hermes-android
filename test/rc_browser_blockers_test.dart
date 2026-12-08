import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/quick_chat_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class RejectingPreferences extends InMemorySharedPreferencesStore {
  RejectingPreferences() : super.empty();
  bool reject = false;
  bool rejectReload = false;
  int attempts = 0;
  @override
  Future<Map<String, Object>> getAll() {
    if (rejectReload) throw StateError('preference reload unavailable');
    return super.getAll();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key.startsWith('flutter.quick_chats_v1_')) {
      attempts++;
      if (reject) return false;
    }
    return super.setValue(valueType, key, value);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Quick promotion rejects false durability and repairs phantom cache before retry',
    () async {
      final platform = RejectingPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final prefs = await SharedPreferences.getInstance();
      final store = QuickChatStore(prefs, connectionId: 'reject');
      final expired = DateTime.now().subtract(const Duration(days: 1));
      await store.record('chat', expiresAt: expired);
      platform.reject = true;
      await expectLater(store.promote('chat'), throwsStateError);
      expect(
        (await store.load()).statusFor('chat', DateTime.now()),
        QuickChatStatus.archived,
      );
      platform.reject = false;
      await store.promote('chat');
      await prefs.reload();
      expect(
        (await QuickChatStore(
          prefs,
          connectionId: 'reject',
        ).load()).statusFor('chat', DateTime.now()),
        QuickChatStatus.promoted,
      );
      expect(platform.attempts, 3);
    },
  );

  test(
    'failed cache repair cannot turn a rejected promotion into later success',
    () async {
      final platform = RejectingPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final prefs = await SharedPreferences.getInstance();
      final original = QuickChatStore(prefs, connectionId: 'repair-retry');
      await original.record(
        'chat',
        expiresAt: DateTime.now().subtract(const Duration(days: 1)),
      );
      platform.reject = true;
      platform.rejectReload = true;
      await expectLater(original.promote('chat'), throwsStateError);
      final replacement = QuickChatStore(prefs, connectionId: 'repair-retry');
      await expectLater(replacement.promote('chat'), throwsStateError);
      expect(
        platform.attempts,
        2,
        reason: 'the phantom cache cannot bypass failed repair',
      );
      platform.reject = false;
      platform.rejectReload = false;
      await replacement.promote('chat');
      await prefs.reload();
      expect(
        (await replacement.load()).statusFor('chat', DateTime.now()),
        QuickChatStatus.promoted,
      );
      expect(platform.attempts, 3);
    },
  );
}
