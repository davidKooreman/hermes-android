import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';
import 'package:hermes_android/core/services/tailnet_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SavedConnection connection({bool enabled = false}) => SavedConnection(
    id: 'connection-1',
    label: 'Gateway',
    host: 'gateway.tailnet.example',
    port: 8642,
    apiKey: '',
    tailnetEnabled: enabled,
  );

  tearDown(() => TailnetRuntime.instance.resetForTesting());

  test(
    'normal SavedConnection factories remain direct without runtime setup',
    () {
      final saved = connection();
      expect(TailnetRuntime.factoryForConnection(saved).tailnetDialer, isNull);
      final api = ApiClient.forConnection(saved);
      final dashboard = DashboardClient.fromConnection(saved);
      api.close();
      dashboard.close();
    },
  );

  test(
    'every SavedConnection REST and WebSocket entry fails closed when enabled',
    () {
      TailnetRuntime.instance.resetForTesting();
      final enabled = connection(enabled: true);
      expect(
        () => TailnetRuntime.factoryForConnection(enabled),
        throwsStateError,
      );
      expect(() => ApiClient.forConnection(enabled), throwsStateError);
      expect(() => DashboardClient.fromConnection(enabled), throwsStateError);
      expect(
        () => DesktopGatewayClient.fromConnection(enabled),
        throwsStateError,
      );
    },
  );

  test('unsupported external and browser topologies cannot opt in', () {
    expect(
      TailnetRuntime.unsupportedReason(
        connection().copyWith(
          desktopGatewayUrl: 'https://external.example:9119',
        ),
      ),
      isNotNull,
    );
    expect(
      TailnetRuntime.unsupportedReason(
        connection().copyWith(
          singleLogin: true,
          signInMethod: 'browser',
          desktopGatewayUrl: 'http://gateway.tailnet.example:8642',
        ),
      ),
      isNotNull,
    );
  });
}
