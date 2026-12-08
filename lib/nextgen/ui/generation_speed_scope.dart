import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/composer/generation_speed.dart';
import '../../core/services/connection_mutation_barrier.dart';
import '../../core/services/ws_client.dart';
import '../data/chat_controller.dart';

import '../../core/widgets/generation_speed.dart';

/// Owns exactly one chat visit. No timers and no global/session text cache.
class NgGenerationSpeedBoundary extends StatefulWidget {
  const NgGenerationSpeedBoundary({
    super.key,
    required this.chat,
    required this.child,
  });
  final NgChatController chat;
  final Widget child;
  @override
  State<NgGenerationSpeedBoundary> createState() =>
      _NgGenerationSpeedBoundaryState();
}

class _NgGenerationSpeedBoundaryState extends State<NgGenerationSpeedBoundary> {
  StreamSubscription<StreamEvent>? _events;
  GenerationSpeed? _speed;
  GenerationSpeedTracker _tracker = GenerationSpeedTracker();
  bool _connected = false;
  bool _liveReady = false;
  final List<Object?> _pendingLive = [];
  String? _stored, _runtime, _profile;
  Object? _epoch, _socket;
  bool _pending = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_ownerChanged);
    widget.chat.gateway.addListener(_ownerChanged);
    ConnectionMutationBarrier.addListener(_ownerChanged);
    _bind();
  }

  @override
  void didUpdateWidget(NgGenerationSpeedBoundary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.chat, widget.chat)) {
      oldWidget.chat.removeListener(_ownerChanged);
      oldWidget.chat.gateway.removeListener(_ownerChanged);
      widget.chat.addListener(_ownerChanged);
      widget.chat.gateway.addListener(_ownerChanged);
      _bind();
    }
  }

  void _ownerChanged() {
    final chat = widget.chat;
    if (_connected != (chat.gateway.socket?.isConnected ?? false) ||
        _pending !=
            ConnectionMutationBarrier.isPending(chat.gateway.connection.id) ||
        !identical(_socket, chat.gateway.socket) ||
        _stored != chat.storedId ||
        _runtime != chat.runtimeId ||
        _profile != chat.gateway.profile ||
        !identical(
          _epoch,
          ConnectionMutationBarrier.capture(chat.gateway.connection.id),
        )) {
      _bind();
      if (mounted) setState(() {});
    }
  }

  void _bind() {
    final chat = widget.chat, gateway = widget.chat.gateway;
    final generation = ++_generation;
    _events?.cancel();
    _speed = null;
    _tracker = GenerationSpeedTracker();
    _liveReady = false;
    _pendingLive.clear();
    _stored = chat.storedId;
    _runtime = chat.runtimeId;
    _profile = gateway.profile;
    _epoch = ConnectionMutationBarrier.capture(gateway.connection.id);
    _socket = gateway.socket;
    _connected = gateway.socket?.isConnected ?? false;
    _pending = ConnectionMutationBarrier.isPending(gateway.connection.id);
    if (_pending) return;
    bool current() =>
        mounted &&
        generation == _generation &&
        identical(chat, widget.chat) &&
        _stored == chat.storedId &&
        _runtime == chat.runtimeId &&
        _profile == gateway.profile &&
        identical(_socket, gateway.socket) &&
        ConnectionMutationBarrier.isCurrent(gateway.connection.id, _epoch);
    void accept(Object? raw) {
      if (!current()) return;
      if (!_liveReady && GenerationSpeed.fromJson(raw)?.live != null) {
        if (_pendingLive.length == 64) _pendingLive.removeAt(0);
        _pendingLive.add(raw);
      }
      if (_tracker.accept(raw, allowLive: _liveReady && _connected)) {
        setState(() => _speed = _tracker.value);
      }
    }

    _events = gateway.events.listen((event) {
      if (!current() || event.sessionId == null) return;
      final sid = event.sessionId!;
      final mapped = gateway.storedIdFor(sid);
      if (mapped != null && mapped != _stored) return;
      if (sid != _runtime && (mapped == null || mapped != _stored)) return;
      final usage = event.data['usage'];
      if (event.type == 'session.usage' ||
          event.type == 'message.complete' ||
          event.type == 'session.info') {
        accept(
          usage is Map
              ? usage['generation_speed']
              : event.data['generation_speed'],
        );
      }
    });
    final target = _runtime;
    final ready = gateway.readyFrame;
    final params = ready?['params'];
    final payload = params is Map ? params['payload'] : null;
    final capabilities = payload is Map ? payload : ready;
    if (target != null &&
        capabilities?['generation_speed_stats'] == true &&
        current()) {
      // One read per binding; old servers can decline it without affecting chat.
      unawaited(
        gateway
            .call('session.stats', {
              'session_id': target,
              if (capabilities?['generation_speed_live'] == true)
                'generation_live': true,
            })
            .then((result) {
              if (!current()) return;
              final raw = result['generation_speed'];
              _liveReady =
                  capabilities?['generation_speed_live'] == true &&
                  GenerationSpeed.fromJson(raw)?.live != null;
              accept(raw);
              if (_liveReady) {
                final pending = List<Object?>.of(_pendingLive);
                _pendingLive.clear();
                for (final observation in pending) {
                  accept(observation);
                }
              }
            })
            .catchError((Object _) {}),
      );
    }
  }

  @override
  void dispose() {
    ++_generation;
    widget.chat.removeListener(_ownerChanged);
    widget.chat.gateway.removeListener(_ownerChanged);
    ConnectionMutationBarrier.removeListener(_ownerChanged);
    _events?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      GenerationSpeedScope(speed: _speed, child: widget.child);
}
