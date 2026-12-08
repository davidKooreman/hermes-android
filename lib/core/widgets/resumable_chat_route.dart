import 'package:flutter/material.dart';

import '../models/session.dart';

/// A pushed chat route whose `/resume` opens the pick in this route's place,
/// for a host with no session list of its own (a pop-out window, a standalone
/// route). The routes under it stay intact.
MaterialPageRoute<void> resumableChatRoute(
  Session session,
  Widget Function(
    Session session,
    Future<void> Function(Session picked) onOpenSession,
  )
  build, {
  void Function(
    MaterialPageRoute<void> route,
    Session session,
    Future<void> closed,
  )?
  onReplaced,
}) {
  late final MaterialPageRoute<void> route;
  route = MaterialPageRoute<void>(
    builder: (_) => build(session, (picked) async {
      final navigator = route.navigator;
      if (navigator == null || !route.isActive) return;
      final next = resumableChatRoute(picked, build, onReplaced: onReplaced);
      final Future<void> closed;
      if (route.isCurrent) {
        closed = navigator.pushReplacement<void, void>(next);
      } else {
        navigator.removeRoute(route);
        closed = navigator.push<void>(next);
      }
      onReplaced?.call(next, picked, closed);
    }),
  );
  return route;
}
