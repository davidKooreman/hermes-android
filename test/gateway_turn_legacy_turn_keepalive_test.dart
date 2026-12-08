// Legacy turn slots on GatewayTurnApplicationController drive the app-wide
// active-turn signal.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/gateway_turn_application_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy turn slots drive the app-wide active-turn signal', () async {
    final controller = GatewayTurnApplicationController(
      sessionFactory: (_) => throw StateError('no recovery session expected'),
    );
    var notifications = 0;
    controller.addTurnActivityListener(() => notifications++);

    expect(controller.hasActiveTurn, isFalse);
    final token = controller.beginLegacyTurn();
    expect(controller.hasActiveTurn, isTrue);
    expect(notifications, greaterThan(0));

    // Two screens may send at once; one settling must not clear the other.
    final second = controller.beginLegacyTurn();
    controller.endLegacyTurn(token);
    expect(controller.hasActiveTurn, isTrue);
    controller.endLegacyTurn(second);
    expect(controller.hasActiveTurn, isFalse);

    // Double-end and foreign tokens must not flip the signal or spam
    // listeners into a spurious start.
    controller.endLegacyTurn(second);
    controller.endLegacyTurn(Object());
    expect(controller.hasActiveTurn, isFalse);

    // Close-interaction contract (reviewer gap): the true→false flip
    // must reach listeners at close (a backgrounded keep-alive gets its
    // stop through the notify path), begin-after-close is inert, and
    // end-after-close never throws.
    final live = controller.beginLegacyTurn();
    expect(controller.hasActiveTurn, isTrue);
    var sawFalseAfterClose = false;
    controller.addTurnActivityListener(
      () =>
          sawFalseAfterClose = sawFalseAfterClose || !controller.hasActiveTurn,
    );
    await controller.close();
    expect(sawFalseAfterClose, isTrue);
    expect(controller.hasActiveTurn, isFalse);
    final inert = controller.beginLegacyTurn();
    expect(controller.hasActiveTurn, isFalse);
    controller.endLegacyTurn(inert);
    controller.endLegacyTurn(live);
    expect(controller.hasActiveTurn, isFalse);
  });
}
