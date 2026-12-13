/// Desktop floating Agent Bubbles child window (`--ares-agent-bubbles-v1`).
///
/// Runs as a credential-free, always-on-top child process on macOS, Windows
/// and Linux when Ares is minimised and Agent Bubbles is enabled with at least
/// one pinned agent. Clicking a bubble pops up a compact mini-chat window on
/// top of whatever is currently on screen; prompts and replies relay over
/// stdin/stdout JSON frames to the primary Ares process.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../../nextgen/nextgen_l10n.dart';
import '../../nextgen/nextgen_preferences.dart';
import '../../nextgen/theme/nextgen_theme.dart';
import '../bots/agent_activity.dart';
import '../bots/pantheon.dart';
import '../desktop/desktop_os.dart';
import 'agent_bubbles_protocol.dart';

const _bubbleWindowChannel = MethodChannel(
  'com.hermesagent.ares/bubble_window',
);

/// Entry point for a child process started with [agentBubblesMarker].
void runAgentBubblesChild(List<String> args) {
  if (args.length != 1 ||
      args.single != agentBubblesMarker ||
      !isDesktopOs ||
      stdioType(stdin) != StdioType.pipe) {
    exit(1);
  }
  final controller = _BubblesChildController();
  final timeout = Timer(const Duration(seconds: 45), () {
    if (!controller.hasInitialSync) exit(1);
  });

  runApp(_AgentBubblesWindowApp(controller: controller));

  WidgetsBinding.instance.addPostFrameCallback((_) {
    stdout.writeln(agentBubblesReady);
  });

  stdin
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .listen(
        (line) {
          final frame = decodeBubbleFrame(line);
          if (frame == null) return;
          switch (frame['type']) {
            case 'sync':
              timeout.cancel();
              controller.applySync(frame);
            case 'reply':
              controller.applyReply(frame);
            case 'close':
              exit(0);
          }
        },
        onDone: () => exit(0),
        onError: (_) => exit(1),
      );
}

class _BubblesChildController extends ChangeNotifier {
  List<BubbleAgent> _agents = const [];
  BubbleAppearance _appearance = const BubbleAppearance();
  String? _selectedAgent;
  bool _hasInitialSync = false;

  List<BubbleAgent> get agents => _agents;
  BubbleAppearance get appearance => _appearance;
  String? get selectedAgent => _selectedAgent;
  bool get hasInitialSync => _hasInitialSync;

  BubbleAgent? get activeAgent {
    final name = _selectedAgent;
    if (name == null) return null;
    for (final a in _agents) {
      if (a.name == name) return a;
    }
    return null;
  }

  void applySync(Map<String, dynamic> frame) {
    _hasInitialSync = true;
    final rawAgents = frame['agents'];
    final next = <BubbleAgent>[
      if (rawAgents is List)
        for (final item in rawAgents) ?BubbleAgent.fromJson(item),
    ];
    _agents = next;
    _appearance = BubbleAppearance.fromJson(frame['appearance']);
    if (_selectedAgent != null &&
        !_agents.any((a) => a.name == _selectedAgent)) {
      _selectedAgent = null;
      unawaited(_notifyWindowSize(expanded: false, count: _agents.length));
    } else if (_selectedAgent == null) {
      unawaited(_notifyWindowSize(expanded: false, count: _agents.length));
    }
    notifyListeners();
  }

  void applyReply(Map<String, dynamic> frame) {
    final updated = BubbleAgent.fromJson(frame['agent']);
    if (updated == null) return;
    _agents = [for (final a in _agents) a.name == updated.name ? updated : a];
    notifyListeners();
  }

  void toggleAgent(String name) {
    if (_selectedAgent == name) {
      _selectedAgent = null;
      unawaited(_notifyWindowSize(expanded: false, count: _agents.length));
    } else {
      _selectedAgent = name;
      unawaited(_notifyWindowSize(expanded: true, count: _agents.length));
      _emit({'type': 'select', 'agent': name});
    }
    notifyListeners();
  }

  void collapse() {
    if (_selectedAgent == null) return;
    _selectedAgent = null;
    unawaited(_notifyWindowSize(expanded: false, count: _agents.length));
    notifyListeners();
  }

  void sendMessage(String agentName, String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final bounded = clean.length > agentBubbleMaxText
        ? clean.substring(0, agentBubbleMaxText)
        : clean;
    // Optimistically append the user's message and mark busy.
    _agents = [
      for (final a in _agents)
        if (a.name == agentName)
          a.copyWith(
            busy: true,
            error: null,
            messages: [
              ...a.messages,
              BubbleMessage(
                role: 'user',
                text: bounded,
                timestampMs: DateTime.now().millisecondsSinceEpoch,
              ),
            ],
          )
        else
          a,
    ];
    notifyListeners();
    _emit({'type': 'send', 'agent': agentName, 'text': bounded});
  }

  void openInMain(String agentName) {
    _emit({'type': 'open_main', 'agent': agentName});
  }

  void dismiss() {
    _emit({'type': 'dismiss'});
    exit(0);
  }

  void _emit(Map<String, Object?> payload) {
    try {
      stdout.writeln(encodeBubbleFrame(payload));
    } catch (_) {}
  }

  Future<void> _notifyWindowSize({
    required bool expanded,
    required int count,
  }) async {
    try {
      await _bubbleWindowChannel.invokeMethod<void>('setExpanded', {
        'expanded': expanded,
        'count': count.clamp(1, 8),
      });
    } catch (_) {
      // Optional native resize hook; safe to ignore when unavailable.
    }
  }
}

/// Top-level app widget for the desktop Agent Bubbles window.
class _AgentBubblesWindowApp extends StatelessWidget {
  const _AgentBubblesWindowApp({required this.controller});

  final _BubblesChildController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final appearance = controller.appearance;
        final look = NextGenLook(
          themeMode: switch (appearance.themeMode) {
            'light' => ThemeMode.light,
            'dark' => ThemeMode.dark,
            _ => ThemeMode.system,
          },
          accent: NgAccent.values.firstWhere(
            (a) => a.name == appearance.accent,
            orElse: () => NgAccent.blue,
          ),
          pureBlack: appearance.pureBlack,
        );
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          // Its own window and engine: the system language, like Ares.
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          themeMode: look.themeMode,
          theme: nextGenTheme(Brightness.light, look),
          darkTheme: nextGenTheme(Brightness.dark, look),
          home: AgentBubblesSurface(
            agents: controller.agents,
            selectedAgent: controller.selectedAgent,
            onToggleAgent: controller.toggleAgent,
            onCollapse: controller.collapse,
            onSend: controller.sendMessage,
            onOpenInMain: controller.openInMain,
            onDismiss: controller.dismiss,
          ),
        );
      },
    );
  }
}

/// Testable Messenger-style floating bubbles + popup mini-chat widget.
class AgentBubblesSurface extends StatefulWidget {
  const AgentBubblesSurface({
    super.key,
    required this.agents,
    required this.selectedAgent,
    required this.onToggleAgent,
    required this.onCollapse,
    required this.onSend,
    required this.onOpenInMain,
    required this.onDismiss,
  });

  final List<BubbleAgent> agents;
  final String? selectedAgent;
  final ValueChanged<String> onToggleAgent;
  final VoidCallback onCollapse;
  final void Function(String agentName, String text) onSend;
  final ValueChanged<String> onOpenInMain;
  final VoidCallback onDismiss;

  @override
  State<AgentBubblesSurface> createState() => _AgentBubblesSurfaceState();
}

class _AgentBubblesSurfaceState extends State<AgentBubblesSurface> {
  final _composer = TextEditingController();
  final _scroll = ScrollController();

  BubbleAgent? get _active {
    final name = widget.selectedAgent;
    if (name == null) return null;
    for (final a in widget.agents) {
      if (a.name == name) return a;
    }
    return null;
  }

  @override
  void didUpdateWidget(covariant AgentBubblesSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedAgent != oldWidget.selectedAgent ||
        (_active?.messages.length ?? 0) !=
            (oldWidget.agents
                    .where((a) => a.name == oldWidget.selectedAgent)
                    .firstOrNull
                    ?.messages
                    .length ??
                0)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _submit() {
    final active = _active;
    if (active == null) return;
    final text = _composer.text.trim();
    if (text.isEmpty) return;
    _composer.clear();
    widget.onSend(active.name, text);
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final active = _active;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (active != null)
                Expanded(
                  child: _MiniChatPopup(
                    key: Key('agent-bubble-popup-${active.name}'),
                    agent: active,
                    composer: _composer,
                    scroll: _scroll,
                    onSend: _submit,
                    onCollapse: widget.onCollapse,
                    onOpenInMain: () => widget.onOpenInMain(active.name),
                  ),
                ),
              if (active != null) const SizedBox(width: 8),
              Container(
                key: const Key('agent-bubble-rail'),
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                decoration: BoxDecoration(
                  color: c.surface.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(color: c.stroke),
                  boxShadow: [
                    BoxShadow(
                      color: NgDepth.shade.withValues(alpha: 0.25),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final agent in widget.agents) ...[
                      _BubbleHead(
                        key: Key('agent-bubble-head-${agent.name}'),
                        agent: agent,
                        selected: agent.name == widget.selectedAgent,
                        onTap: () => widget.onToggleAgent(agent.name),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Tooltip(
                      message: _bubbleL10n(context).ng_bubbles_hide,
                      child: InkWell(
                        key: const Key('agent-bubble-dismiss'),
                        customBorder: const CircleBorder(),
                        onTap: widget.onDismiss,
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: c.surface2,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.stroke),
                          ),
                          child: Icon(Icons.close, size: 16, color: c.text2),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BubbleHead extends StatelessWidget {
  const _BubbleHead({
    super.key,
    required this.agent,
    required this.selected,
    required this.onTap,
  });

  final BubbleAgent agent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final god = pantheonGod(agent.god) ?? pantheonGods.first;
    return Tooltip(
      message: agent.title,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? c.accent : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: PantheonMedallion(
                god: god,
                tone: agent.tone,
                size: 46,
                activity: agent.busy
                    ? AgentActivity.working
                    : agent.error != null
                    ? AgentActivity.error
                    : AgentActivity.idle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniChatPopup extends StatelessWidget {
  const _MiniChatPopup({
    super.key,
    required this.agent,
    required this.composer,
    required this.scroll,
    required this.onSend,
    required this.onCollapse,
    required this.onOpenInMain,
  });

  final BubbleAgent agent;
  final TextEditingController composer;
  final ScrollController scroll;
  final VoidCallback onSend;
  final VoidCallback onCollapse;
  final VoidCallback onOpenInMain;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final god = pantheonGod(agent.god) ?? pantheonGods.first;
    return Material(
      color: c.surface,
      elevation: 10,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: c.stroke),
        ),
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: c.surface2,
                border: Border(bottom: BorderSide(color: c.stroke)),
              ),
              child: Row(
                children: [
                  PantheonMedallion(god: god, tone: agent.tone, size: 30),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          agent.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                        if (agent.busy)
                          Text(
                            _bubbleL10n(context).ng_bubbles_working,
                            style: TextStyle(fontSize: 11, color: c.accent),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('agent-bubble-open-main'),
                    tooltip: _bubbleL10n(context).ng_bubbles_open_in_ares,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    onPressed: onOpenInMain,
                    icon: Icon(Icons.open_in_new_rounded, color: c.text2),
                  ),
                  IconButton(
                    key: const Key('agent-bubble-collapse'),
                    tooltip: _bubbleL10n(context).ng_bubbles_collapse,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    onPressed: onCollapse,
                    icon: Icon(Icons.close_rounded, color: c.text2),
                  ),
                ],
              ),
            ),
            // Messages
            Expanded(
              child: agent.messages.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          _bubbleL10n(
                            context,
                          ).ng_bubbles_start_chat(agent.title),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: c.text3),
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: scroll,
                      padding: const EdgeInsets.all(10),
                      itemCount: agent.messages.length,
                      itemBuilder: (context, index) {
                        final msg = agent.messages[index];
                        return Align(
                          alignment: msg.isUser
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 8,
                            ),
                            constraints: const BoxConstraints(maxWidth: 260),
                            decoration: BoxDecoration(
                              color: msg.isUser ? c.accent : c.surface2,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: SelectableText(
                              msg.text,
                              style: TextStyle(
                                fontSize: 13,
                                color: msg.isUser ? c.onAccent : c.text,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (agent.error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                child: Text(
                  agent.error!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.danger),
                ),
              ),
            // Composer
            Container(
              padding: const EdgeInsets.fromLTRB(10, 6, 8, 8),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.stroke)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('agent-bubble-composer'),
                      controller: composer,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => onSend(),
                      style: TextStyle(fontSize: 13, color: c.text),
                      decoration: InputDecoration(
                        hintText: _bubbleL10n(
                          context,
                        ).ng_bubbles_message_hint(agent.title),
                        hintStyle: TextStyle(fontSize: 13, color: c.text3),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: c.stroke),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    key: const Key('agent-bubble-send'),
                    tooltip: _bubbleL10n(context).ng_bubbles_send,
                    onPressed: agent.busy ? null : onSend,
                    icon: Icon(
                      Icons.send_rounded,
                      size: 18,
                      color: agent.busy ? c.text3 : c.accent,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The bubble window's strings: its own Localizations when it has them,
/// else Ares's current ones.
AppLocalizations _bubbleL10n(BuildContext context) =>
    Localizations.of<AppLocalizations>(context, AppLocalizations) ?? ngL;
