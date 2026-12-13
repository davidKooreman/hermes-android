import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../nextgen/nextgen_l10n.dart';
import '../../nextgen/theme/nextgen_theme.dart';
import 'agent_bubbles_platform.dart';
import 'agent_bubbles_prefs.dart';

/// Settings card for Agent Bubbles.
///
/// Hidden completely on unsupported platforms (including iOS, which forbids
/// floating overlays over other apps).
class AgentBubblesSettingsCard extends StatefulWidget {
  const AgentBubblesSettingsCard({super.key, this.prefs, this.platform});

  final AgentBubblesPrefs? prefs;
  final AgentBubblesPlatform? platform;

  @override
  State<AgentBubblesSettingsCard> createState() =>
      _AgentBubblesSettingsCardState();
}

class _AgentBubblesSettingsCardState extends State<AgentBubblesSettingsCard> {
  AgentBubblesPrefs get _prefs => widget.prefs ?? AgentBubblesPrefs.instance;
  AgentBubblesPlatform get _platform =>
      widget.platform ?? AgentBubblesPlatform.instance;

  AndroidBubblesStatus? _androidStatus;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    if (!_prefs.loaded) {
      unawaited(_prefs.load());
    }
    if (_isAndroid) {
      unawaited(_refreshAndroidStatus());
    }
  }

  Future<void> _refreshAndroidStatus() async {
    final status = await _platform.getAndroidStatus();
    if (mounted) setState(() => _androidStatus = status);
  }

  @override
  Widget build(BuildContext context) {
    if (!supportsAgentBubbles) return const SizedBox.shrink();
    final c = NgColors.of(context);
    return ListenableBuilder(
      listenable: _prefs,
      builder: (context, _) {
        final enabled = _prefs.enabled;
        final pinned = _prefs.pinnedAgents;
        final status = _androidStatus;
        return Card(
          key: const ValueKey('ng-agent-bubbles-card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                key: const ValueKey('ng-agent-bubbles-toggle'),
                secondary: Icon(Icons.bubble_chart_outlined, color: c.accent),
                title: Text(ngL.ng_bubbles_title),
                subtitle: Text(ngL.ng_bubbles_subtitle),
                value: enabled,
                onChanged: (value) => unawaited(_prefs.setEnabled(value)),
              ),
              if (enabled) ...[
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pinned.isEmpty
                            ? ngL.ng_bubbles_none_pinned
                            : ngL.ng_bubbles_pinned_count(
                                pinned.length,
                                maxPinnedAgentBubbles,
                              ),
                        style: TextStyle(fontSize: 12.5, color: c.text2),
                      ),
                      if (pinned.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final name in pinned)
                              InputChip(
                                key: ValueKey('ng-bubble-pin-$name'),
                                label: Text(
                                  name == 'default' ? 'Hermes' : name,
                                ),
                                onDeleted: () =>
                                    unawaited(_prefs.setPinned(name, false)),
                              ),
                          ],
                        ),
                      ],
                      if (_isAndroid && status != null) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                status.bubblesAllowed
                                    ? ngL.ng_bubbles_android_allowed
                                    : ngL.ng_bubbles_android_allow,
                                style: TextStyle(fontSize: 12, color: c.text3),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton(
                              key: const ValueKey(
                                'ng-agent-bubbles-android-settings',
                              ),
                              onPressed: () async {
                                await _platform.openAndroidBubbleSettings();
                                await _refreshAndroidStatus();
                              },
                              child: Text(ngL.ng_bubbles_android_settings),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
