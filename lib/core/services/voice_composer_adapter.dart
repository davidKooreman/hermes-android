import 'dart:async';

import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../parked_automotive.dart';

typedef VoiceStatusCallback = void Function(String status);
typedef VoiceErrorCallback = void Function(String message);
typedef VoiceResultCallback =
    void Function({required String transcript, required bool isFinal});

/// Requested silence pause window for manual dictation.
/// Native speech providers may still end earlier on silence.
const manualDictationPauseFor = Duration(seconds: 8);

/// Injectable boundary around speech recognition.
///
/// The composer controller depends only on this contract, so widget and unit
/// tests never initialize the microphone or a platform plugin.
abstract interface class VoiceComposerAdapter {
  Future<bool> get hasPermission;

  Future<bool> initialize({
    required VoiceStatusCallback onStatus,
    required VoiceErrorCallback onError,
  });

  Future<void> listen({
    required VoiceResultCallback onResult,
    String? localeId,
  });

  Future<void> stop();

  Future<void> cancel();

  void dispose();
}

class SpeechToTextVoiceComposerAdapter implements VoiceComposerAdapter {
  /// Bounded wait after capture stops (`notListening` or platform `stop` ACK)
  /// for `speech_to_text` to deliver its final result or `done` status.
  ///
  /// Exceeds `SpeechToText.defaultFinalTimeout` (2000ms) so the plugin's own
  /// partial-to-final promotion runs first when partial speech exists, while
  /// still guaranteeing cleanup when a platform never emits `done`.
  static const defaultFinalResultTimeout = Duration(milliseconds: 2500);

  final SpeechToText _speechToText;
  final Duration finalResultTimeout;

  VoiceStatusCallback? _onStatus;
  VoiceErrorCallback? _onError;
  VoiceResultCallback? _onResult;

  int _generation = 0;
  bool _disposed = false;
  bool _sessionActive = false;
  bool _captureStopped = false;
  bool _finalDelivered = false;
  bool _doneDelivered = false;
  bool _pluginStopInvoked = false;

  Future<void>? _pendingListen;
  Future<void>? _pendingStop;
  Future<void>? _pendingCancel;
  Future<void>? _pluginStopFuture;
  Completer<void>? _terminalCompleter;
  Completer<void>? _cancelCompleter;
  Timer? _finalDeadlineTimer;

  SpeechToTextVoiceComposerAdapter({
    SpeechToText? speechToText,
    this.finalResultTimeout = defaultFinalResultTimeout,
  }) : _speechToText = speechToText ?? SpeechToText();

  @override
  Future<bool> get hasPermission =>
      isParkedAutomotive ? Future.value(false) : _speechToText.hasPermission;

  @override
  Future<bool> initialize({
    required VoiceStatusCallback onStatus,
    required VoiceErrorCallback onError,
  }) {
    if (isParkedAutomotive || _disposed) return Future.value(false);
    _onStatus = onStatus;
    _onError = onError;
    return _speechToText.initialize(
      onStatus: _handleStatus,
      onError: (SpeechRecognitionError error) => _handleError(error.errorMsg),
    );
  }

  @override
  Future<void> listen({
    required VoiceResultCallback onResult,
    String? localeId,
  }) async {
    if (isParkedAutomotive) throw UnsupportedError('Voice capture disabled');
    if (_disposed) return;

    final generation = ++_generation;
    _completeSessionSignals(canceled: true);
    _cancelFinalDeadline();
    _sessionActive = false;
    _onResult = null;

    final priorStop = _pendingStop;
    if (priorStop != null) {
      try {
        await priorStop;
      } catch (_) {}
    }
    final priorCancel = _pendingCancel;
    if (priorCancel != null) {
      try {
        await priorCancel;
      } catch (_) {}
    }
    if (_disposed || generation != _generation) return;

    _sessionActive = true;
    _captureStopped = false;
    _finalDelivered = false;
    _doneDelivered = false;
    _pluginStopInvoked = false;
    _onResult = onResult;
    _terminalCompleter = Completer<void>();
    _cancelCompleter = Completer<void>();

    final listenFuture = _speechToText.listen(
      listenOptions: SpeechListenOptions(
        listenFor: const Duration(seconds: 60),
        pauseFor: manualDictationPauseFor,
        partialResults: true,
        cancelOnError: true,
        listenMode: ListenMode.dictation,
        localeId: localeId,
      ),
      onResult: (SpeechRecognitionResult result) => _handleResult(
        generation: generation,
        transcript: result.recognizedWords,
        isFinal: result.finalResult,
      ),
    );
    _pendingListen = listenFuture;
    try {
      await listenFuture;
      if (_disposed || generation != _generation) {
        unawaited(_speechToText.cancel().catchError((Object _) {}));
      }
    } catch (_) {
      if (generation == _generation) {
        _finishSession(generation);
      }
      rethrow;
    } finally {
      if (identical(_pendingListen, listenFuture)) {
        _pendingListen = null;
      }
    }
  }

  @override
  Future<void> stop() {
    if (isParkedAutomotive || _disposed) return Future.value();
    final existing = _pendingStop;
    if (existing != null) return existing;
    if (!_sessionActive) {
      return _pluginStopFuture ?? Future.value();
    }
    final generation = _generation;
    final future = _stop(generation);
    _pendingStop = future;
    return future.whenComplete(() {
      if (identical(_pendingStop, future)) {
        _pendingStop = null;
      }
    });
  }

  Future<void> _stop(int generation) async {
    _captureStopped = true;
    final listenInFlight = _pendingListen;
    if (listenInFlight != null) {
      try {
        await listenInFlight;
      } catch (_) {}
      if (_disposed || generation != _generation) return;
    }

    final alreadyTerminal =
        _finalDelivered ||
        _doneDelivered ||
        !_sessionActive ||
        (_terminalCompleter?.isCompleted ?? true);

    final pluginStop = _invokePluginStopOnce();
    final cancelSignal = _cancelCompleter;
    try {
      if (cancelSignal != null && !cancelSignal.isCompleted) {
        await Future.any<void>([pluginStop, cancelSignal.future]);
      } else {
        await pluginStop;
      }
    } catch (_) {
      if (generation == _generation) {
        _finishSession(generation);
      }
      rethrow;
    }

    if (_disposed || generation != _generation) return;

    if (alreadyTerminal ||
        _finalDelivered ||
        _doneDelivered ||
        !_sessionActive) {
      _finishSession(generation);
      return;
    }

    final terminal = _terminalCompleter;
    if (terminal != null && !terminal.isCompleted) {
      _armFinalDeadline(generation);
      await terminal.future;
    }

    if (generation == _generation) {
      _finishSession(generation);
    }
  }

  Future<void> _invokePluginStopOnce() {
    if (_pluginStopInvoked) {
      return _pluginStopFuture ?? Future.value();
    }
    _pluginStopInvoked = true;
    final future = _speechToText.stop();
    _pluginStopFuture = future;
    unawaited(future.then<void>((_) {}, onError: (Object _) {}));
    return future.whenComplete(() {
      if (identical(_pluginStopFuture, future)) {
        _pluginStopFuture = null;
      }
    });
  }

  @override
  Future<void> cancel() {
    if (isParkedAutomotive) return Future.value();
    final generation = _generation;
    ++_generation;
    _finishSession(generation, canceled: true);
    _pluginStopInvoked = true;
    final future = _speechToText.cancel();
    _pendingCancel = future;
    return future.whenComplete(() {
      if (identical(_pendingCancel, future)) {
        _pendingCancel = null;
      }
    });
  }

  void _handleResult({
    required int generation,
    required String transcript,
    required bool isFinal,
  }) {
    if (_disposed ||
        generation != _generation ||
        !_sessionActive ||
        _finalDelivered) {
      return;
    }
    if (isFinal) {
      _finalDelivered = true;
      _cancelFinalDeadline();
      _completeTerminal();
    }
    _onResult?.call(transcript: transcript, isFinal: isFinal);
  }

  void _handleStatus(String status) {
    if (_disposed || !_sessionActive) return;
    final normalized = status.toLowerCase();
    if (normalized == 'listening') {
      if (_captureStopped || _finalDelivered || _doneDelivered) return;
      _onStatus?.call('listening');
      return;
    }
    if (normalized == 'notlistening') {
      if (_finalDelivered || _doneDelivered) return;
      if (!_captureStopped) {
        _captureStopped = true;
        _armFinalDeadline(_generation);
      }
      _onStatus?.call('notListening');
      return;
    }
    if (normalized == 'done') {
      final generation = _generation;
      final needsPluginCleanup = !_pluginStopInvoked && !_finalDelivered;
      _doneDelivered = true;
      _finishSession(generation);
      if (needsPluginCleanup) {
        _pluginStopInvoked = true;
        unawaited(_speechToText.cancel().catchError((Object _) {}));
      }
      _onStatus?.call('done');
      return;
    }
    if (normalized == 'stopped' || normalized == 'canceled') {
      final generation = _generation;
      _finishSession(generation);
      _onStatus?.call(normalized);
    }
  }

  void _handleError(String message) {
    if (_disposed || !_sessionActive) return;
    final generation = _generation;
    final needsPluginCleanup = !_pluginStopInvoked;
    _finishSession(generation);
    if (needsPluginCleanup) {
      _pluginStopInvoked = true;
      unawaited(_speechToText.cancel().catchError((Object _) {}));
    }
    _onError?.call(message);
  }

  void _armFinalDeadline(int generation) {
    if (_finalDeadlineTimer != null ||
        _disposed ||
        generation != _generation ||
        !_sessionActive ||
        _finalDelivered ||
        _doneDelivered) {
      return;
    }
    _finalDeadlineTimer = Timer(
      finalResultTimeout,
      () => _onFinalDeadline(generation),
    );
  }

  void _onFinalDeadline(int generation) {
    if (_disposed ||
        generation != _generation ||
        !_sessionActive ||
        _finalDelivered ||
        _doneDelivered) {
      return;
    }
    _finalDeadlineTimer = null;
    final wasStopPending = _pendingStop != null;
    _finishSession(generation);
    if (!wasStopPending) {
      if (!_pluginStopInvoked) {
        _pluginStopInvoked = true;
        unawaited(_speechToText.cancel().catchError((Object _) {}));
      }
      _onStatus?.call('stopped');
    }
  }

  void _cancelFinalDeadline() {
    _finalDeadlineTimer?.cancel();
    _finalDeadlineTimer = null;
  }

  void _completeTerminal() {
    final terminal = _terminalCompleter;
    if (terminal != null && !terminal.isCompleted) {
      terminal.complete();
    }
  }

  void _completeSessionSignals({bool canceled = false}) {
    _completeTerminal();
    if (canceled) {
      final cancelSignal = _cancelCompleter;
      if (cancelSignal != null && !cancelSignal.isCompleted) {
        cancelSignal.complete();
      }
    }
  }

  void _finishSession(int generation, {bool canceled = false}) {
    _cancelFinalDeadline();
    _completeSessionSignals(canceled: canceled);
    if (canceled || generation == _generation) {
      _sessionActive = false;
      _onResult = null;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final generation = _generation;
    ++_generation;
    _finishSession(generation, canceled: true);
    _pluginStopInvoked = true;
    if (!isParkedAutomotive) {
      unawaited(_speechToText.cancel().catchError((Object _) {}));
    }
  }
}
