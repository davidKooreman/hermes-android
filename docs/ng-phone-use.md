# Phone use (engineering notes)

User guide for remote servers: [`phone-use-remote-setup.md`](phone-use-remote-setup.md), also bundled in the app and shown from Settings → Phone use.

## What it is

Hermes (the on-device runtime or any remote Hermes server) gets a `phone` toolset of 20 tools. Every tool is **client-executed**: Hermes sends one `client.tool` server→client request to the Ares app attached to the calling session; Ares checks its switches, asks the user when needed, runs the action through its Android AccessibilityService / intents / providers, and answers with JSON. One design serves local and remote accounts identically.

| Tool | Category | Changes state | Android mechanism |
|---|---|---|---|
| `phone_status` | — | no | settings + service state |
| `phone_screen_read` | screen_read | no | accessibility tree summary (text, actionable elements `eN` with bounds/centre, foreground package) |
| `phone_screenshot` | screen_read | no | `AccessibilityService.takeScreenshot` (API 30+), JPEG ≤1280 px, multimodal envelope |
| `phone_tap` | screen_control | yes | node click (walks to a clickable ancestor) or gesture at x,y; long press |
| `phone_type` | screen_control | yes | `ACTION_SET_TEXT` on focused field / element |
| `phone_swipe`, `phone_scroll` | screen_control | yes | gesture path / scroll actions (fallback swipe) |
| `phone_navigate` | screen_control | yes | global back / home / recents / notifications / quick settings |
| `phone_open_app`, `phone_open_url` | apps | yes | launcher intent by label/package; http(s) `ACTION_VIEW` only |
| `phone_calendar_read` | calendar | no | `CalendarContract.Instances` (READ_CALENDAR) |
| `phone_calendar_create` | calendar | yes | `ACTION_INSERT` (user taps Save) |
| `phone_contacts_search` | contacts | no | Phone/Email filter URIs (READ_CONTACTS) |
| `phone_sms_draft`, `phone_call_draft` | messaging | yes | `ACTION_SENDTO smsto:` / `ACTION_DIAL` only — never sends or calls |
| `phone_alarm` | alarms | yes | `AlarmClock` SET_ALARM / SET_TIMER / SHOW_ALARMS with UI |
| `phone_location` | location | no | last known location; coarse grant rounded to ~1 km |
| `phone_notifications_read` | notifications | no | opt-in `NotificationListenerService.activeNotifications` (nothing buffered) |
| `phone_clipboard_read`, `phone_clipboard_write` | clipboard | read / yes | `ClipboardManager` (Android 10+ reads only while Ares is foreground) |

### Google Play version

The Google Play bundle (`ARES_PLAY_BUILD=true`) ships without `PhoneAccessibilityService`
(`android/app/src/play/AndroidManifest.xml` removes it; `scripts/verify_play_bundle.py` fails the
bundle if any accessibility service is declared). Google Play does not accept an assistant that
reads and controls the screen through the Accessibility API. In that build the `screen_read` and
`screen_control` categories are absent: Settings does not list them, and the seven screen tools
answer `phone_unavailable`. Every other category works as described here.

## Data flow

```
model ── phone_tap ──▶ ares_phone plugin handler (hermes_plugins/ares_phone)
                       └─ agent.client_tools.ask_client_tool("phone","tap",args)
                           └─ agent.client_tool_callback  (installed per session/turn by the host)
                               └─ server request `client.tool` {toolset, tool, args} on the session's socket
Ares WsClient ─▶ NextGenGateway (answerableMethods ∋ client.tool) ─▶ owning NgChatController
   └─ PhoneToolRequestBroker: toolset/tool check → status (toggles) → approval card if needed
       └─ PhoneUsePlatform.execute ─ MethodChannel com.hermesagent.ares/phone_use
           └─ :app PhoneUseHost (reflection) ─▶ PhoneUseHostApi.execute ─▶ PhoneUseBridge (pool + timeout)
               └─ PhoneUseEngine (policy, audit) ─▶ AndroidPhoneDevice ─▶ PhoneAccessibilityService / intents
   ◀─ JSON {"value": "<tool JSON>"} response ── handler returns it (screenshots become a multimodal envelope)
```

## Session scoping (capability is a property of the session)

- Ares declares, per connection, `client.capabilities {client_toolsets: ["phone"]}` — a **separate** call made only when the backend's capabilities reply says `client_toolsets: true` and Phone use is supported and switched on (`ws_client.dart::_declareClientToolsets`). An older backend never sees the unknown key.
- The plugin calls `agent.client_tools.register_client_toolset("phone")` and registers its tools with `default_platforms=("ares-client",)` (a label no surface uses), so the toolset is off by default everywhere.
- When the legacy host builds a session's agent (`tui_gateway/agent_factory.py::_make_agent`), `session_toolset_overrides` folds `phone` in for sessions whose attached transport declared it and **disables** it for every other session, including the `enabled_toolsets=None` "all toolsets" case. TUI, Desktop, CLI and messaging sessions never get it, whatever their config says. A user's `agent.disabled_toolsets: [phone]` still wins.
- Client toolsets are never deferred behind `tool_search` (they are session-gated like the GUI surfaces).
- Nothing reads process env. A label grants nothing: the phone still enforces its own consent.

Config to enable on any Hermes home (on-device or remote): install the plugin dir and

```yaml
plugins:
  enabled: [ares_phone]
```

Do not add `phone` to `platform_toolsets` (that would offer it to every session on that platform).

## Hermes core patch (needed; minimal, generic)

There is no plugin-only route in the fork: server requests need a declared contract, `client.capabilities` rejects unknown keys, and desktop GUI callbacks are wired by the hosts. `docs/patches/hermes-client-toolsets.patch` (against fork `de9a4a4936e3b32d5c32757630347ad2d8db3359`, applies cleanly, 10 files, +314/−6) adds:

- `agent/client_tools.py` (new): registry of client toolsets, transport declaration, per-session overrides, `ask_client_tool` (reaches the running turn's agent via `agent.subagent_lifecycle.get_active_subagent_parent()`, which `turn_facade` binds for every turn).
- `tui_gateway/contracts/liveness.py`: `client_toolsets` param + result flag; `tui_gateway/contracts/server_requests.py`: `client.tool` contract (`{toolset, tool, args}` → `ValueResult`); regenerated `apps/shared/src/gateway-contract.{generated.ts,openrpc.json}`.
- `tui_gateway/methods_voice.py`: record the declaration on the transport.
- `tui_gateway/agent_factory.py`: fold-in/withhold at agent build + `client_tool_callback` → `_ask("client.tool", sid, …)`.
- `gateway/local_desktop_ui.py`: the same callback per local-viewer turn on the session authority (`ask_viewer`, `replay=False`).
- `tools/deferral.py`: client toolsets stay direct.
- `tests/agent/test_client_tools.py`.

Worker A / parent owns applying it to the fork. **Gap:** on the session-authority gateway path the per-turn callback is wired, but the toolset fold-in is not: the frozen, persisted launch policy (`gateway/session_policy.py::_resolve_toolsets`, called from `gateway/session_local.py`) has no client-declaration input yet. Until A adds that, phone tools stay hidden (safe) on authority sessions. The legacy standalone path covers the embedded runtime and remote `hermes dashboard` servers.

## Approvals and safety

- **Approval lives on the phone.** The per-category "allow without asking" policy is on the device, which a remote server cannot know, and a server-side Hermes approval plus an on-device check would double-prompt. So the broker shows the existing NextGen approval card (Allow once / Deny) for every state-changing call unless that category allows it, and always for a **replayed** state-changing request (its first delivery may already have acted). Hermes treats the result like any other tool result.
- Never a hang: deny → `user_denied`; no answer within 120 s → `approval_timeout`; Ares backgrounded/paused/detached → `app_backgrounded`; server cancel → the card disappears and nothing runs; a request no open chat owns is left to the server deadline (`request.cancel`). The plugin's action wait is 150 s, read wait 30 s; the socket closing makes Hermes return `phone_unavailable`.
- Fences (as for approval/clarify): only the chat whose `runtimeId`/`storedId` matches the request's `session_id` and that is `draftOwnerCurrent` accepts it; after every await the broker re-checks that owner and that the **identical** raw request is still open in `gateway.openRequests` (A→B→A-safe). An action never *starts* for a stale owner/request; a finished action is answered only while its request is still open; a cancelled request is never answered late.
- Kotlin `PhoneUseEngine`/`PhonePolicy` re-check independently on every call: master off → `phone_use_disabled`; category off → `category_disabled`; any `com.hermesagent.*` window or node (incl. a coordinate over an Ares window) → `self_app_blocked`; permission controller / package installer → `protected_app_blocked`; tap/type on `isPassword` → `password_field_blocked` (password text is never copied out of the node, and summaries show a placeholder). SMS/calls are drafts only; URLs http(s) only; phone numbers digits/formatting only (no USSD).
- Audit: `files/phone_use/audit.jsonl` (file-locked, bounded 500–1000 entries) records tool, category, allowed/result, target package and safe details (ids, coordinates, lengths), never typed text, bodies, clipboard contents or queries. Shown under Settings → Phone use → Activity, with Clear.
- Settings: `files/phone_use/settings.json`, atomic temp+rename, read fresh per call; anything malformed fails closed (only literal JSON `true` enables).

## Ares files

- Kotlin `android/local-runtime-android/src/main/kotlin/com/hermesagent/ares/phoneuse/`: `PhoneUseModel`, `PhonePolicy`, `ScreenSummary`, `PhoneIntentSpecs`, `PhoneAuditLog`, `PhoneUseSettingsStore`, `PhoneUseEngine` (pure, JVM-tested); `PhoneAccessibilityService`, `PhoneNotificationListener`, `AndroidPhoneDevice`, `PhoneUseBridge`, `PhoneUseHostApi`. `res/xml/ares_phone_use_accessibility.xml`, `res/values/ares_phone_use_strings.xml`, manifest additions (read-only permissions, launcher `<queries>`, the two system-bound services in the main process).
- `:app`: `PhoneUseHost.kt` (reflective channel host; stub `supported:false` in non-local builds) + one line in `MainActivity.configureFlutterEngine`.
- Dart: `lib/core/services/phone_use_platform.dart`, `lib/nextgen/data/phone_tool_requests.dart`, `lib/nextgen/ui/phone_use_settings.dart`, `lib/nextgen/ui/phone_use_remote_guide.dart`; small hooks in `chat_controller.dart` (route `client.tool` → broker, approval card parse, `answerApproval` routing), `nextgen_gateway.dart` (`answerableMethods`), `ws_client.dart` (declaration), `settings_page.dart` (one row), `pubspec.yaml` (asset entry only).
- Hermes plugin: `hermes_plugins/ares_phone/` (`plugin.yaml`, `__init__.py`, `tools.py`).

## Embedded runtime enablement (for B / parent)

1. Bundle a Hermes snapshot that includes `docs/patches/hermes-client-toolsets.patch` (runtime archive + lock).
2. Ship `hermes_plugins/ares_phone/` with the runtime and copy it to `$HERMES_HOME/plugins/ares_phone/` at start (real files, not the Chaquopy zip importer).
3. Add `plugins: {enabled: [ares_phone]}` to the generated `config.yaml`. Keep `platform_toolsets.cli: []`: the fold-in adds `phone` only for the Ares session.
4. The current on-device model is text-only and will not call tools; a tool-capable model (or cloud provider from worker A's profile) is needed to use them in chat.

## Limits

- English-only strings in the new UI (no l10n keys added, to avoid touching shared ARB files).
- Toggling Phone use affects chats created after the next connection; existing agents keep their tool list (Kotlin still refuses when switched off).
- If Ares and another client attach to one session, only the agent's build-time declaration counts; a desktop window that answers `client.tool` would answer -32601 (refusal).
- Clipboard read in background returns null (Android 10+); screenshots need API 30+; `FLAG_SECURE` windows capture black.
- Not physical-device tested.
