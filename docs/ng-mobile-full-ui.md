# NextGen UI for the full on-device Hermes profile (worker C)

Branch `feat/mobile-full-runtime-ui`, base `420632af`. Dart UI only — no
`android/**` or Python runtime changes.

## What changed

1. **Capability-driven notices instead of "zero tools".**
   - The empty-chat greeting on the device account is built from server data
     (`GET /api/model/info`, `GET /api/tools/toolsets`, `GET /api/model/options`)
     through `NgModelCapabilities` (`lib/nextgen/data/model_capabilities.dart`):
     - on-device model → "This chat uses the on-device model: text only, no
       tools, and it works only while Ares is open…"
     - cloud model with enabled tool sets → "`<model>` can use tools here:
       Terminal, Web…" (labels come from the server)
     - cloud model with no enabled tool sets → "`<model>` has no tools turned on here…"
     - unknown/failed → neutral "Hermes is running on this device." (never
       claims tools or their absence). A failed read is retried after 30 s or
       after an explicit invalidate.
   - The Local Hermes screen, connect option and Settings pill follow the
     native `getCapabilities().basicChatTextOnly` flag: text-only runtimes keep
     the honest experimental notice; the full profile shows the new notice.
     Remote accounts are unchanged.
2. **Provider setup for the device account.** Previously hidden for
   `isLocalDevice`: Settings items `models`, `ng.models.picker`,
   `provider.oauth`. All now shown. New `NgCloudProvidersPage`
   (`lib/nextgen/ui/cloud_providers_page.dart`):
   - API keys from `GET /api/env` (grouped with the existing
     `providerKeyGroups`), entry dialog → `POST /api/providers/validate`
     (blocks only on `ok:false, reachable:true`) → `PUT /api/env
     {key, value, provider_setup: true}`; remove → `DELETE /api/env`.
   - Provider sign-in (OAuth/device flows) via `ProviderOAuthScreen` with the
     same client; default model via `NgModelsPage`; named endpoints via
     `ModelAdminScreen(endpoints)`.
   - Secrets: obscured, no suggestions/IME learning/autofill; the controller
     is cleared and disposed on close; the value exists only in that field and
     the single request body to the authenticated loopback dashboard. Nothing
     is logged or written to preferences (asserted by the loopback test).
   - Entry points: onboarding step, Settings → Local Hermes → **Cloud
     providers** (works while a remote account is active: the page then owns a
     device-scoped `DashboardClient.fromConnection` and closes it), and a row in
     the model picker for the device account.
3. **Onboarding:** after "Run Hermes on this device" → *Use this device*, the
   local screen is replaced by **Connect a cloud provider (optional)**
   (`NgCloudProviderOnboardingStep`) with *Connect a cloud provider* and *Skip
   for now*. The account is already saved; `onConnected` fires exactly once on
   Skip/finish.
4. **Per-chat model badges** (device account only, existing picker): the
   on-device model shows "On device · text only · foreground only"; cloud
   models show "Tools: …" or "No tools" from the server. Unknown → no badge.
   On-device detection: provider `ares-local` / `custom:ares-local` /
   `custom-ares-local`, unless the server overrides it (below).
5. **Background toggle:** Settings → Local Hermes → "Keep working in
   background for cloud models" (`LocalCloudBackgroundController`). Enabling
   requests notification permission (`TurnNotificationService`), then calls
   native `setBackgroundEnabled(true)`; the preference
   `ares_local_cloud_background_enabled` (non-secret, device-local) is saved
   only after native confirms. Denied permission / missing native bridge /
   other failure keep the switch off with a specific message. On settings open
   a saved `true` is re-asserted to native.
6. **Tool approvals:** no device-account gating exists in the approval path.
   Verified over a real loopback WS with the device account (ticket auth):
   an `approval.request` shows "Allow this command?" and *Allow once* sends
   `approval.respond {choice: once}`.

## Contracts for other workers

### Worker B — MethodChannel `com.hermesagent.ares/local_runtime` (additive)

Dart: `LocalRuntimeBackgroundPlatform` / `MethodChannelLocalRuntimeBackground`
in `lib/core/services/local_runtime_platform.dart`.

| method | args | reply |
|---|---|---|
| `setBackgroundEnabled` | `{enabled: bool}` | `{ok: bool, enabled: bool, errorCode?: String, error?: String}` |
| `runtimeCapabilities` | none | map, e.g. `{profile: 'full'\|'text_only', backgroundSupported: bool, backgroundEnabled: bool, localModelForegroundOnly: true, notificationPermission: 'granted'\|'denied'\|'not_required'}` |

- `MissingPluginException`/`notImplemented` → treated as `errorCode:
  'unavailable'` (UI: "This build can't keep Hermes running in the background
  yet."). `errorCode: 'permission_denied'` maps to the notification message.
- Enabling should keep **cloud-model** turns alive with a persistent
  notification; the on-device model stays foreground-only.
- Please report `basicChatTextOnly: false` in `getCapabilities` for the full
  profile; it switches the Local Hermes notices. Absent = `true` (legacy).
- `runtimeCapabilities` is defined but not yet consumed by the UI.

### Worker A — dashboard data the UI reads

- Uses only standard endpoints: `model/info`, `model/options`,
  `tools/toolsets` (`enabled` + `label`), `env`, `providers/validate`,
  `providers/oauth/*`, `model/set`, `providers/custom-endpoints`.
- Optional per-provider override on `model/options` rows:
  `mobile_runtime: {on_device: bool, tools: bool, background: bool}`.
  `tools: false` → "No tools" even when tool sets are enabled (per-model
  gating); `on_device` overrides the `ares-local` slug rule; `background:
  false` marks foreground-only. Absent → fallback rules above.
- Per-model granularity beyond provider is not modelled yet.

## Tests

- `test/local_full_runtime_ui_test.dart` (10): onboarding step (skip/connect),
  Settings items + Cloud providers entry (local active, remote active),
  background toggle (granted/denied/unavailable), native notices (full vs
  text-only).
- `test/local_full_runtime_loopback_test.dart` (7, real HttpServer/WS with
  session-token + ticket auth): greeting on-device / cloud tools / no tools,
  picker badges, key entry wire + no persistence, approval over the device
  account, `NgModelCapabilities` wire parsing incl. `mobile_runtime` gating.
- `test/local_runtime_integration_test.dart`: two expectations inverted
  intentionally (device account now offers provider setup; greeting no longer
  states zero tools/no cloud before the server confirms).
- l10n: 39 new keys in all 14 catalogs (source order, placeholders checked).

## Limits

- No device/emulator run; native background and `runtimeCapabilities` depend
  on worker B. OAuth flows are reused, not re-verified against the embedded
  dashboard (loopback is exempt from the HTTPS rule in `DashboardClient`).
- Composer model pill unchanged (badges are in the picker sheet).
- Non-English strings are first-pass translations.
