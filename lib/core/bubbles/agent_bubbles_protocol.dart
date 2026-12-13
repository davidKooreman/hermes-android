import 'dart:convert';

import 'package:flutter/foundation.dart';

/// OS command-line marker for the desktop floating Agent Bubbles child process.
const String agentBubblesMarker = '--ares-agent-bubbles-v1';
const String agentBubblesReady = 'ARES_AGENT_BUBBLES_READY_V1';
const String agentBubblesFailed = 'ARES_AGENT_BUBBLES_FAILED_V1';

/// Maximum characters sent in a single bubble message.
const int agentBubbleMaxText = 4000;

@immutable
class BubbleMessage {
  const BubbleMessage({
    required this.role,
    required this.text,
    this.timestampMs,
  });

  /// `'user'` or `'assistant'`.
  final String role;
  final String text;
  final int? timestampMs;

  bool get isUser => role == 'user';

  Map<String, Object?> toJson() => {
    'role': role,
    'text': text,
    if (timestampMs != null) 'ts': timestampMs,
  };

  static BubbleMessage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final role = raw['role'];
    final text = raw['text'];
    if (role is! String || text is! String) return null;
    final ts = raw['ts'];
    return BubbleMessage(
      role: role == 'user' ? 'user' : 'assistant',
      text: text,
      timestampMs: ts is int ? ts : null,
    );
  }
}

@immutable
class BubbleAgent {
  const BubbleAgent({
    required this.name,
    required this.title,
    required this.god,
    required this.tone,
    this.busy = false,
    this.unread = 0,
    this.messages = const [],
    this.error,
    this.iconPngBase64,
  });

  /// Canonical profile name (e.g. `'default'`, `'researchbot'`).
  final String name;
  final String title;
  final String god;
  final String tone;
  final bool busy;
  final int unread;
  final List<BubbleMessage> messages;
  final String? error;

  /// Optional 96x96 PNG base64 of the Pantheon avatar (used by Android Bubbles).
  final String? iconPngBase64;

  BubbleAgent copyWith({
    String? title,
    String? god,
    String? tone,
    bool? busy,
    int? unread,
    List<BubbleMessage>? messages,
    Object? error = _unset,
    String? iconPngBase64,
  }) => BubbleAgent(
    name: name,
    title: title ?? this.title,
    god: god ?? this.god,
    tone: tone ?? this.tone,
    busy: busy ?? this.busy,
    unread: unread ?? this.unread,
    messages: messages ?? this.messages,
    error: identical(error, _unset) ? this.error : error as String?,
    iconPngBase64: iconPngBase64 ?? this.iconPngBase64,
  );

  Map<String, Object?> toJson({bool includeIcon = false}) => {
    'name': name,
    'title': title,
    'god': god,
    'tone': tone,
    'busy': busy,
    'unread': unread,
    'messages': [for (final m in messages) m.toJson()],
    if (error != null) 'error': error,
    if (includeIcon && iconPngBase64 != null) 'iconPngBase64': iconPngBase64,
  };

  static BubbleAgent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final title = raw['title'] is String && (raw['title'] as String).isNotEmpty
        ? raw['title'] as String
        : name;
    final god = raw['god'] is String && (raw['god'] as String).isNotEmpty
        ? raw['god'] as String
        : 'hermes';
    final tone = raw['tone'] is String && (raw['tone'] as String).isNotEmpty
        ? raw['tone'] as String
        : 'theme';
    final rawMessages = raw['messages'];
    final messages = <BubbleMessage>[
      if (rawMessages is List)
        for (final item in rawMessages) ?BubbleMessage.fromJson(item),
    ];
    return BubbleAgent(
      name: name.trim(),
      title: title,
      god: god,
      tone: tone,
      busy: raw['busy'] == true,
      unread: raw['unread'] is int ? raw['unread'] as int : 0,
      messages: messages,
      error: raw['error'] is String ? raw['error'] as String : null,
      iconPngBase64: raw['iconPngBase64'] is String
          ? raw['iconPngBase64'] as String
          : null,
    );
  }
}

const Object _unset = Object();

@immutable
class BubbleAppearance {
  const BubbleAppearance({
    this.themeMode = 'system',
    this.accent = 'blue',
    this.pureBlack = false,
    this.locale = 'en',
  });

  final String themeMode;
  final String accent;
  final bool pureBlack;
  final String locale;

  Map<String, Object> toJson() => {
    'themeMode': themeMode,
    'accent': accent,
    'pureBlack': pureBlack,
    'locale': locale,
  };

  static BubbleAppearance fromJson(Object? raw) {
    if (raw is! Map) return const BubbleAppearance();
    return BubbleAppearance(
      themeMode: raw['themeMode'] is String
          ? raw['themeMode'] as String
          : 'system',
      accent: raw['accent'] is String ? raw['accent'] as String : 'blue',
      pureBlack: raw['pureBlack'] == true,
      locale: raw['locale'] is String && (raw['locale'] as String).isNotEmpty
          ? raw['locale'] as String
          : 'en',
    );
  }
}

/// Encodes a JSON line frame for stdin/stdout IPC.
String encodeBubbleFrame(Map<String, Object?> payload) => jsonEncode(payload);

/// Decodes a JSON line frame; returns null on malformed lines.
Map<String, dynamic>? decodeBubbleFrame(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty || !trimmed.startsWith('{')) return null;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {
    // Ignore malformed lines.
  }
  return null;
}
