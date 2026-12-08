# Phone use on iOS

iOS implements a safe, App Store–compliant subset of the Ares **Phone use** feature (see [`ng-phone-use.md`](ng-phone-use.md) for the cross-platform design and Android reference).

Everything runs through the same `com.hermesagent.ares/phone_use` Flutter `MethodChannel`, uses the same fail-closed settings and policy model (master toggle off by default, every category off by default, every call audited without storing sensitive payloads), and keeps user-confirmable actions as system drafts.

## What works on iOS

Supported categories (`supported_categories`): **`apps`, `calendar`, `contacts`, `messaging`, `location`, `clipboard`**.

| Tool wire | Category | iOS mechanism & behaviour |
|---|---|---|
| `status` | — | Reports master switch, enabled/supported categories, iOS version, and per-permission status (`accessibility_connected` and `notification_listener_connected` are always `false`). |
| `open_url` | `apps` | Opens `http://` and `https://` URLs only via `UIApplication.shared.open`. Rejects non-HTTP(S) schemes, whitespace, and control characters. |
| `open_app` | `apps` | Launches apps strictly by bare URL scheme (e.g. `maps:`, `music:`, `shortcuts:`). Rejects plain app names, bundle IDs, web URLs, Ares's own `hermes:` scheme, and URLs carrying paths/queries/numbers. Checks `UIApplication.shared.canOpenURL` first and returns `app_not_found` if unavailable. |
| `calendar_read` | `calendar` | Reads EventKit events in a bounded time window (`0–366` days, `1–100` events), returning the same `events` / `from_ms` / `to_ms` fields as Android `CalendarContract.Instances`. Requires full calendar access (`EKAuthorizationStatus.fullAccess` on iOS 17+, `.authorized` on iOS 15–16). |
| `calendar_create` | `calendar` | Presents `EKEventEditViewController` pre-filled with the event on the main thread. Nothing is written silently: the user taps **Add** or **Cancel**, and the result reports `saved` / `cancelled` / `action` when the sheet dismisses (or `timeout` if the channel timeout elapses). |
| `contacts_search` | `contacts` | Searches `CNContactStore` off the main thread by name, phone number, or email address, returning `{contacts: [{name, phones, emails}]}`. |
| `sms_draft` | `messaging` | Presents `MFMessageComposeViewController` pre-filled with validated phone numbers (digits and formatting only, no USSD `*`/`#`) and optional body. Never sends automatically; reports `sent` / `cancelled` / `action` on dismissal. |
| `call_draft` | `messaging` | Opens a validated `tel:` URL via `UIApplication.shared.open`. iOS displays its own call confirmation prompt; Ares never places calls automatically. |
| `location` | `location` | One-shot `CLLocationManager.requestLocation()` under **When In Use** authorization. When the user grants Reduced Accuracy, coordinates are rounded to 2 decimal places (~1 km) and `accuracy_m` is floored to `1000.0` with `precision: "coarse"`, matching Android coarse location. |
| `clipboard_read` | `clipboard` | Reads `UIPasteboard.general.string` on the main thread (max 10,000 chars). On iOS 16+, iOS shows the system paste permission banner when reading clipboard contents from another app. |
| `clipboard_write` | `clipboard` | Writes text (1–10,000 chars) to `UIPasteboard.general.string` on the main thread. |

## What does not work on iOS (and why)

Every unsupported tool is refused fail-closed:
- If the master switch is **off**, it returns `phone_use_disabled`.
- If the master switch is **on**, it returns `{"ok": false, "error": "phone_unavailable", "message": "Not available on iPhone."}` and records an audit entry.

| Tool wire(s) | Category | Why unavailable on iOS |
|---|---|---|
| `screen_read`, `screenshot` | `screen_read` | iOS forbids apps from reading other apps' view hierarchies or capturing screenshots outside their own process. There is no third-party Accessibility Service equivalent to Android. |
| `tap`, `type`, `swipe`, `scroll`, `navigate` | `screen_control` | iOS does not allow apps to inject synthetic touch, text, or system navigation events into other apps or SpringBoard. |
| `notifications_read` | `notifications` | iOS provides no public API analogous to Android's `NotificationListenerService` for reading other apps' notifications. |
| `alarm` | `alarms` | iOS exposes no public API or URL scheme to create alarms or timers in the built-in Clock app. |

Additionally, `openAccessibilitySettings` and `openNotificationAccessSettings` on the channel always return `false` on iOS.

## Permissions and `Info.plist` keys

All usage strings are declared in `ios/Runner/Info.plist`:

| Key | Value |
|---|---|
| `NSCalendarsFullAccessUsageDescription` | `Phone use lets Hermes read your calendar when you ask it to. You can turn this off in Settings → Phone use.` |
| `NSCalendarsUsageDescription` | `Phone use lets Hermes read your calendar when you ask it to. You can turn this off in Settings → Phone use.` |
| `NSContactsUsageDescription` | `Phone use lets Hermes search your contacts when you ask it to. You can turn this off in Settings → Phone use.` |
| `NSLocationWhenInUseUsageDescription` | `Phone use lets Hermes use your location when you ask it to. You can turn this off in Settings → Phone use.` |

- **No Always location**: `NSLocationAlwaysUsageDescription` and `NSLocationAlwaysAndWhenInUseUsageDescription` are intentionally omitted, and `requestAlwaysAuthorization()` is never called. Location is strictly one-shot while Ares is in use.
- **Calendar access on iOS 17+**: `requestPermission {group: "calendar"}` calls `EKEventStore.requestFullAccessToEvents` on iOS 17+ (and `requestAccess(to: .event)` on iOS 15–16). Write-only access is treated as not granted for `calendar_read` because EventKit requires `.fullAccess` to query events.
- **Denied permissions**: When a permission is denied or restricted, `calendar_read`, `contacts_search`, and `location` never crash and return Android's permission-denied shape: `{"ok": false, "error": "permission_missing", "message": "..."}`. Calling `requestPermission` when previously denied opens the iOS Settings page for Ares (`UIApplication.openSettingsURLString`) and returns `false` so the user can re-enable it.
- **`LSApplicationQueriesSchemes`**: `ios/Runner/Info.plist` declares a minimal allowlist so `UIApplication.canOpenURL` can probe common Apple schemes without triggering iOS query-scheme limits:
  `maps`, `music`, `shortcuts`, `mailto`, `sms`, `tel`, `facetime`, `calshow`, `x-apple-reminderkit`.

## Channel contract (`com.hermesagent.ares/phone_use`)

Registered in `ios/Runner/SceneDelegate.swift` via `PhoneUsePlugin` (`ios/Runner/PhoneUse/PhoneUsePlugin.swift`), matching Kotlin `PhoneUseHost` / `PhoneUseHostApi`:

- **`getStatus`** -> `Map`:
  - `supported`: `true`
  - `sdkInt`: `0`
  - `screenshotSupported`: `false`
  - `packageName`: app bundle identifier (`com.hermesagent.ares`)
  - `settings`: `{version: 1, master_enabled: Bool, categories: {...}, allow_without_asking: {...}}`
  - `accessibilityEnabled`: `false`
  - `notificationAccessEnabled`: `false`
  - `permissions`: `{calendar: Bool, contacts: Bool, location: Bool, locationFine: Bool}`
  - **`supported_categories`** *(addition for cross-platform UI/broker)*: `["apps", "calendar", "contacts", "messaging", "location", "clipboard"]`
- **`saveSettings {settings}`** -> persists the Android-compatible JSON object in `UserDefaults` (`com.hermesagent.ares.phone_use.settings.v1`), appends a `"settings"` audit entry, and returns the updated `getStatus` map. Only literal JSON/boolean `true` enables any toggle (fail-closed on malformed or coerced input).
- **`readAudit {limit}`** -> newest-first list of audit entries (limit clamped to `1..500`), persisted as JSON-lines under `Library/Application Support/phone_use/audit.jsonl` and compacted lazily to 500 entries (same cap as Kotlin `PhoneAuditLog`). Audit entries never store clipboard contents, SMS bodies, contact queries, URL paths/tokens, or coordinates.
- **`clearAudit`** -> clears persisted audit log and returns `true`.
- **`requestPermission {group}`** (`"calendar"`, `"contacts"`, `"location"`) -> `Bool`.
- **`openAccessibilitySettings` / `openNotificationAccessSettings`** -> `false`.
- **`openAppSettings`** -> opens Ares's iOS Settings screen and returns `Bool`.
- **`execute {method, args, timeoutMs?}`** -> returns the tool result map directly (`{"ok": true, ...}` or `{"ok": false, "error": "...", "message": "..."}`), matching Kotlin `PhoneUseHostApi.execute` (the Dart `PhoneToolRequestBroker` wraps this in `{"value": "<json>"}` for the gateway).

## App Store privacy implications

When completing **App Privacy** in App Store Connect for builds that ship iOS Phone use:

| Data type | Collected? | Purpose | Linked to user? | Tracking? |
|---|---|---|---|---|
| **Calendar** (Events) | Only when the user enables Calendar phone use and asks a remote Hermes server to read events | **App Functionality** | Only if sent to the user's configured remote Hermes server; never collected by Ares itself | **No** |
| **Contacts** (Name, Phone, Email) | Only when the user enables Contacts phone use and asks a remote Hermes server to search contacts | **App Functionality** | Only if sent to the user's configured remote Hermes server; never collected by Ares itself | **No** |
| **Precise Location** | Only if the user grants Precise When-In-Use location and asks a remote Hermes server for location | **App Functionality** | Only if sent to the user's configured remote Hermes server; never collected by Ares itself | **No** |
| **Coarse Location** | Only if the user grants Reduced Accuracy When-In-Use location and asks a remote Hermes server for location | **App Functionality** | Only if sent to the user's configured remote Hermes server; never collected by Ares itself | **No** |

Additional App Review notes:
- **Opt-in by default**: Master switch and every category default to **off**; Ares does not request Calendar, Contacts, or Location permissions on launch—only when the user explicitly requests them from **Settings → Phone use**.
- **No background data collection**: No Always location permission, no background fetches, no silent calendar writes, and no silent SMS/call sending.
- **Privacy manifest (`PrivacyInfo.xcprivacy`)**: Settings persistence uses `UserDefaults` (Required Reason API category `NSPrivacyAccessedAPICategoryUserDefaults`, reason `CA92.1` — app-only preferences). Include `CA92.1` when maintaining the app's `PrivacyInfo.xcprivacy`.
