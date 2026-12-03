import 'dart:async';

import 'package:flutter/widgets.dart';

import '../services/voice_composer_adapter.dart';

/// Owns a single dictation session and edits only its controlled replacement
/// range. Recognition callbacks never have access to chat submission.
class VoiceComposerController extends ChangeNotifier {
  static const defaultFinalResultTimeout = Duration(milliseconds: 3000);

  final TextEditingController textController;
  final VoiceComposerAdapter adapter;
  final Duration finalResultTimeout;

  Timer? _elapsedTimer;
  Timer? _finalDeadlineTimer;
  TextEditingValue? _startValue;
  int? _replacementStart;
  int? _replacementEnd;
  bool _needsLeadingSeparator = false;
  bool _needsTrailingSeparator = false;
  bool _available = false;
  bool _listening = false;
  bool _awaitingFinal = false;
  bool _paused = false;
  bool _receivedSpeech = false;
  bool _acceptResults = false;
  bool _stopping = false;
  bool _disposed = false;
  int _generation = 0;
  Future<bool>? _pendingStart;
  Future<void>? _pendingStop;
  Future<void>? _release;

  bool get starting => _pendingStart != null;
  bool get releasing => _release != null;

  Future<void> settle() async {
    await _pendingStart;
    await _pendingStop;
    await _release;
  }

  Duration _elapsed = Duration.zero;
  String? _status;

  VoiceComposerController({
    required this.textController,
    required this.adapter,
    this.finalResultTimeout = defaultFinalResultTimeout,
  });

  bool get available => _available;
  bool get listening => _listening;
  bool get paused => _paused;
  Duration get elapsed => _elapsed;
  String? get status => _status;

  void clearPaused() {
    if (_disposed || !_paused) return;
    _paused = false;
    _notify();
  }

  Future<bool> initialize({bool requestPermission = false}) async {
    try {
      if (!requestPermission && !await adapter.hasPermission) {
        _available = false;
        _status = null;
        _notify();
        return false;
      }
      _available = await adapter.initialize(
        onStatus: _handleStatus,
        onError: _handleError,
      );
      _status = _available ? null : 'Speech recognition is unavailable';
    } catch (error) {
      _available = false;
      _status = 'Voice setup failed: $error';
    }
    _notify();
    return _available;
  }

  Future<bool> start({String? localeId}) {
    if (_disposed || _listening || starting) return Future.value(false);
    final generation = ++_generation;
    if (_paused) {
      _paused = false;
    }
    final flight = _start(generation, localeId);
    _pendingStart = flight;
    _notify();
    return flight.whenComplete(() {
      if (identical(_pendingStart, flight)) {
        _pendingStart = null;
        _notify();
      }
    });
  }

  Future<bool> _start(int generation, String? localeId) async {
    final pendingStop = _pendingStop;
    if (pendingStop != null) {
      try {
        await pendingStop;
      } catch (_) {}
    }
    if (_disposed || generation != _generation) return false;
    final release = _release;
    if (release != null) {
      try {
        await release;
      } catch (_) {}
    }
    if (_disposed || generation != _generation) return false;
    if (!_available && !await initialize(requestPermission: true)) return false;
    if (_disposed || generation != _generation) return false;

    _startValue = textController.value;
    final insertion = _validSelectionOrEnd(_startValue!);
    _configureReplacement(_startValue!, insertion);
    _receivedSpeech = false;
    _paused = false;
    _awaitingFinal = false;
    _acceptResults = true;
    _listening = true;
    _status = 'Listening';
    _startElapsedTimer();
    _notify();

    try {
      await adapter.listen(
        onResult: ({required transcript, required isFinal}) {
          if (_disposed || generation != _generation) return;
          _handleResult(transcript: transcript, isFinal: isFinal);
        },
        localeId: localeId,
      );
      return !_disposed && generation == _generation;
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _handleError(error.toString());
      }
      return false;
    }
  }

  Future<void> stop() {
    if (_disposed) return Future.value();
    if (!_listening) {
      if (starting) {
        return _revokePendingStart();
      }
      return Future.value();
    }
    final inFlight = _pendingStop;
    if (inFlight != null) return inFlight;

    final generation = _generation;
    final future = _stopActive(generation);
    _pendingStop = future;
    return future.whenComplete(() {
      if (identical(_pendingStop, future)) {
        _pendingStop = null;
      }
    });
  }

  Future<void> _revokePendingStart() async {
    ++_generation;
    _acceptResults = false;
    _stopping = false;
    _awaitingFinal = false;
    _cancelFinalDeadline();
    _clearSession();
    final pending = _pendingStart;
    final previousRelease = _release;
    final release = _setRelease(
      Future.wait([
        if (previousRelease != null) previousRelease.catchError((Object _) {}),
        adapter.cancel().catchError((Object _) {}),
      ]).then((_) {}),
    );
    await release;
    await pending;
  }

  Future<void> _stopActive(int generation) async {
    _stopping = true;
    _cancelFinalDeadline();
    Object? stopError;
    try {
      await adapter.stop();
    } catch (error) {
      stopError = error;
    } finally {
      if (!_disposed && generation == _generation) {
        _stopping = false;
        _awaitingFinal = false;
        if (_listening || _acceptResults) {
          _acceptResults = false;
          _finishListening(status: stopError?.toString());
          _clearSession();
        } else if (stopError != null) {
          _status = stopError.toString();
          _notify();
        }
      }
    }
  }

  Future<void> cancel() async {
    if (_disposed) return;
    ++_generation;
    _acceptResults = false;
    _stopping = false;
    _pendingStop = null;
    _awaitingFinal = false;
    _cancelFinalDeadline();
    final snapshot = _listening ? _startValue : null;
    _finishListening(status: null);
    if (snapshot != null) textController.value = snapshot;
    _clearSession();
    final previousRelease = _release;
    try {
      final release = _setRelease(
        Future.wait([
          if (previousRelease != null)
            previousRelease.catchError((Object _) {}),
          adapter.cancel(),
        ]).then((_) {}),
      );
      await release;
      await _pendingStart;
    } catch (error) {
      if (!_disposed) {
        _status = error.toString();
        _notify();
      }
    }
  }

  void _handleResult({required String transcript, required bool isFinal}) {
    if (_disposed || !_acceptResults) return;
    final recognized = transcript.trim();
    if (recognized.isEmpty) {
      if (isFinal) {
        _cancelFinalDeadline();
        if (_stopping) {
          _acceptResults = false;
          return;
        }
        final generation = _generation;
        final shouldPause = _receivedSpeech;
        _acceptResults = false;
        _finishListening(status: null, paused: shouldPause);
        _clearSession();
        unawaited(_setRelease(_stopAdapterAfterFinal(generation)));
      }
      return;
    }

    _receivedSpeech = true;
    final value = textController.value;
    var start = _replacementStart;
    var end = _replacementEnd;
    if (start == null ||
        end == null ||
        start < 0 ||
        end < start ||
        end > value.text.length) {
      final fallback = _validSelectionOrEnd(value);
      start = fallback.start;
      end = fallback.end;
      _configureReplacement(value, fallback);
    }

    final leading =
        _needsLeadingSeparator && !_isClosingPunctuation(recognized[0])
        ? ' '
        : '';
    final trailing =
        _needsTrailingSeparator &&
            !_isOpeningPunctuation(recognized[recognized.length - 1])
        ? ' '
        : '';
    final replacement = '$leading$recognized$trailing';
    final updated = value.text.replaceRange(start, end, replacement);
    final caret = start + leading.length + recognized.length;
    textController.value = value.copyWith(
      text: updated,
      selection: TextSelection.collapsed(offset: caret),
      composing: TextRange.empty,
    );
    _replacementStart = start;
    _replacementEnd = start + replacement.length;
    if (isFinal) {
      _cancelFinalDeadline();
      if (_stopping) {
        _acceptResults = false;
        _status = 'Dictation ready to edit';
        _notify();
        return;
      }
      final generation = _generation;
      _acceptResults = false;
      _finishListening(status: 'Dictation ready to edit', paused: true);
      _clearSession();
      unawaited(_setRelease(_stopAdapterAfterFinal(generation)));
    } else {
      if (!_awaitingFinal && !_stopping) {
        _status = 'Listening';
      }
      _notify();
    }
  }

  Future<void> _stopAdapterAfterFinal(int generation) async {
    try {
      await adapter.stop();
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _paused = false;
        _status = error.toString();
        _notify();
      }
    }
  }

  Future<void> _cancelAdapterAfterDeadline() async {
    try {
      await adapter.cancel();
    } catch (_) {}
  }

  void _handleStatus(String status) {
    if (_disposed) return;
    final normalized = status.toLowerCase();
    if (normalized == 'listening') {
      if (!_acceptResults || _awaitingFinal || _stopping) return;
      _listening = true;
      _status = 'Listening';
      _notify();
      return;
    }
    if (normalized == 'notlistening') {
      if (_stopping || !_listening || !_acceptResults || _awaitingFinal) return;
      _awaitingFinal = true;
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      _armFinalDeadline(_generation);
      _notify();
      return;
    }
    if (normalized == 'stopped' || normalized == 'canceled') {
      if (_stopping || !_listening) return;
      _cancelFinalDeadline();
      _acceptResults = false;
      _finishListening(status: null, paused: false);
      _clearSession();
      return;
    }
    if (normalized == 'done') {
      if (_stopping || !_listening) return;
      _cancelFinalDeadline();
      final shouldPause = _receivedSpeech;
      _acceptResults = false;
      _finishListening(status: null, paused: shouldPause);
      _clearSession();
    }
  }

  void _handleError(String message) {
    if (_disposed || (!_listening && !_acceptResults)) return;
    _cancelFinalDeadline();
    _acceptResults = false;
    _stopping = false;
    _finishListening(status: message, paused: false);
    _clearSession();
  }

  void _armFinalDeadline(int generation) {
    if (_finalDeadlineTimer != null || _disposed || generation != _generation) {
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
        _stopping ||
        !_listening ||
        !_awaitingFinal) {
      return;
    }
    _finalDeadlineTimer = null;
    _acceptResults = false;
    _finishListening(status: null, paused: false);
    _clearSession();
    unawaited(_setRelease(_cancelAdapterAfterDeadline()));
  }

  void _cancelFinalDeadline() {
    _finalDeadlineTimer?.cancel();
    _finalDeadlineTimer = null;
  }

  Future<void> _setRelease(Future<void> raw) {
    late final Future<void> tracked;
    tracked = raw.whenComplete(() {
      if (identical(_release, tracked)) {
        _release = null;
        _notify();
      }
    });
    _release = tracked;
    unawaited(tracked.then<void>((_) {}, onError: (Object _) {}));
    _notify();
    return tracked;
  }

  TextSelection _validSelectionOrEnd(TextEditingValue value) {
    final selection = value.selection;
    if (selection.isValid &&
        selection.start >= 0 &&
        selection.end >= selection.start &&
        selection.end <= value.text.length) {
      return selection;
    }
    return TextSelection.collapsed(offset: value.text.length);
  }

  void _configureReplacement(TextEditingValue value, TextSelection selection) {
    _replacementStart = selection.start;
    _replacementEnd = selection.end;
    _needsLeadingSeparator =
        selection.start > 0 &&
        value.text
            .substring(selection.start - 1, selection.start)
            .trim()
            .isNotEmpty;
    _needsTrailingSeparator =
        selection.end < value.text.length &&
        value.text
            .substring(selection.end, selection.end + 1)
            .trim()
            .isNotEmpty;
  }

  bool _isClosingPunctuation(String character) =>
      '.,!?;:)]}'.contains(character);

  bool _isOpeningPunctuation(String character) => '([{'.contains(character);

  void _startElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsed = Duration.zero;
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !_listening) return;
      _elapsed += const Duration(seconds: 1);
      _notify();
    });
  }

  void _finishListening({required String? status, bool paused = false}) {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _elapsed = Duration.zero;
    _listening = false;
    _awaitingFinal = false;
    _paused = paused;
    _status = status;
    _notify();
  }

  void _clearSession() {
    _startValue = null;
    _replacementStart = null;
    _replacementEnd = null;
    _needsLeadingSeparator = false;
    _needsTrailingSeparator = false;
    _receivedSpeech = false;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    _acceptResults = false;
    _stopping = false;
    _pendingStop = null;
    _listening = false;
    _awaitingFinal = false;
    _paused = false;
    _receivedSpeech = false;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _cancelFinalDeadline();
    _elapsed = Duration.zero;
    adapter.dispose();
    super.dispose();
  }
}
