import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/chat_presentation_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

SavedConnection connection(String profile) => SavedConnection(
  id: 'same-server',
  label: 'Server',
  host: 'example.test',
  port: 443,
  apiKey: '',
  useHttps: true,
  singleLogin: true,
  desktopGatewayUrl: 'https://example.test',
  gatewayProfile: profile,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'ordinary stored-chat drafts are isolated for identical session IDs across profiles',
    () async {
      final a = ChatPresentationRegistry.forConnection(connection('work'));
      final b = ChatPresentationRegistry.forConnection(connection('home'));
      final first = a.chatFor('shared-session').openWriter();
      first.edit('private work draft');
      await first.close();
      final other = b.chatFor('shared-session').openWriter();
      expect(
        await other.read(),
        anyOf(isNull, isEmpty),
        reason: 'Home must not read Work text',
      );
      other.edit('private home draft');
      await other.close();
      final back = a.chatFor('shared-session').openWriter();
      expect(
        await back.read(),
        'private work draft',
        reason: 'Home must not overwrite Work',
      );
      await back.close();
      a.close();
      b.close();
    },
  );
}
