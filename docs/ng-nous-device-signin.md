# Nous / device-OAuth sign-in on on-device Hermes

## Scope

Branch `fix/nous-device-signin`, based on `64330fbe91f7edefb2476b11f7f2b4fc348c557b`.
This change repairs the shared provider OAuth screen used by the on-device Hermes account without
changing the embedded Hermes fork. The runtime lock remains fork
`ac696a8de263828fa40047385c11de8338bd24db`, archive SHA-256
`0635e913cbece3bf6fdc27d99a9cb375a7e6146e0fccadb6ad23cadfa7618d9a`.
No push, tag, publish, production signing, real provider credential, or physical-phone claim.

## Implementation and safety review

- `ProviderOAuthScreen` polls immediately when an existing device session returns to the foreground,
  while retaining the in-flight-poll identity fence and never polling in the background.
- Every host-catalog `device_code` provider gets the same large monospaced `SelectableText` user code
  and Copy control. Copy success changes the button to `Code copied`; no code or credential is logged.
- Approval becomes `Connected` only after an authenticated catalog readback through the same scoped
  `DashboardClient` finds exactly one matching provider with `logged_in: true`. It does not claim an
  email/account identity. Failed, missing, ambiguous, or logged-out readback retains the existing
  verification-unavailable state.
- Denied, expired, cancelled, host-error, start-error, and poll/network-error states are terminal and
  expose Retry. Cancellation, expiry, disposal, and profile replacement keep their existing host
  cleanup and generation fences.
- Successful approval invalidates `NgModelCapabilities` through the account's own client. Cloud
  providers also reloads its keys; the Models entrypoint reloads its model-settings controller.
- The only URL relaxation is HTTPS on a non-default port for exact loopback hosts `localhost`,
  `127.0.0.1`, and `::1`. Remote non-default ports, non-HTTPS schemes, userinfo, fragments, whitespace,
  controls, and backslashes remain rejected. No provider gate was broadened: PKCE, Qwen legacy,
  Anthropic, Claude Code, and other host-CLI/external cards remain disabled where they were before.
- `tools/nous_signin_proof.py` binds to host loopback, uses synthetic grants/tokens only, suppresses
  request logging, and never logs headers, forms, tokens, or credentials. The Python test checks the
  pending → browser-approved grant contract and a scripted inference reply.

## Final gates

All Flutter commands used
`env -u PYTHONPATH python3 /Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py -- ...`.
Tests used `--no-pub -j1 --reporter json`; exit codes were captured without a pipe. JSON counts below
exclude hidden loading records and require the terminal `done` event.

| Gate | Result |
|---|---|
| Provider selection: `provider_oauth_loopback_test`, `provider_oauth_test`, `provider_oauth_l10n_test`, `hermes_sign_in_test`, `local_full_runtime_loopback_test` | **exit 0; 153/153 visible passed**, 5 hidden, 0 skipped/error/unfinished, terminal success |
| Regression selection: the five provider files plus `composer_review_regression_ng_test`, `chat_composer_keyboard_test`, `composer_context_meter_test`, `model_management_screen_test` | **exit 1 as expected; 201 passed / 14 failed**, 215 visible, 9 hidden, 0 skipped, 14 error events, 0 unfinished |
| Failed-name comparison against `docs/ng-mobile-full-integration-evidence.json` | **exact set equality: 14 expected = 14 actual; 0 new, 0 missing** |
| Whole `flutter analyze --no-pub --fatal-infos` | **exit 0, No issues found** |
| `python3 -m unittest python_tests.test_nous_signin_proof -v` | **exit 0, 1/1 passed** |

The 14 failures are the already documented composer-review ×7, context-meter ×2, attachment keyboard
reorder, tiny IME viewport, named endpoint protection, api_url/user-defined rows, and missing mTLS
identity cases. No failing test was disabled or relabelled green. This is the requested regression
selection, not the entire Flutter repository suite.

Machine-readable final results and raw JSON are in ignored `build/nous-signin-evidence/`:
`final-provider.json`, `final-regression.json`, `final-analyze.log`, and `final-gates-summary.json`.
The earlier genuine real-loopback RED (7 failed / 1 passed) is preserved as `red-loopback.json`; the
final run above is GREEN.

## Emulator proof

Device: shared `MedScriptAudit35`, Android API 35, `emulator-5580`; package only
`com.hermesagent.ares.localdebug` / **Ares Local Test**. Every tap, text input, swipe, and key event
re-read top-resumed activity immediately beforehand. The separate `emulator-5554` was
`MedScriptAudit36` with MedScript foreground and was not touched. The requested emulator option
`-no-boot-ani` is rejected by this emulator binary, so the supported equivalent `-no-boot-anim` was
used with the other requested arguments.

The proof used the actual embedded Hermes runtime and Ares UI, `adb reverse tcp:18443 tcp:18443`, the
existing synthetic CA in `build/nous-signin-evidence/tls/`, and the HTTPS scripted Nous/device-OAuth +
OpenAI-compatible inference server. No real Nous account or provider network was used.

### Successful observations

1. **Code and copy:** a fresh flow displayed **`NOUS-LOOP-42`** in the large bold monospaced code
   style. `Copy code` changed to **`Code copied`**. `Open provider in browser` opened Chrome at
   `https://127.0.0.1:18443/device?user_code=NOUS-LOOP-42`. Chrome showed the expected synthetic-CA
   certificate error (`Your connection is not private` / `NET::ERR_CERT_AUTHORITY_INVALID`), not a
   loaded provider page.
2. **Approval:** approval was performed with the stub's host-side `/approve` control endpoint. The
   scripted token endpoint had returned `authorization_pending` before approval and issued only a
   synthetic grant after it.
3. **Connected readback:** `final-connected.png` / `.xml` show **`Connected`**, the Nous row
   **`Host reports credentials available; account identity unverified.`**, and `Sign in again`.
   `NOUS-LOOP-42`, Copy, Open, Cancel, waiting, progress, Retry, and error UI are absent.
4. **Refreshed models:** `final-model-picker2.png` / `.xml` show a **NOUS PORTAL** section containing
   `anthropic/claude-fable-5.2`, `anthropic/claude-opus-5.5`,
   `anthropic/claude-sonnet-5.5`, `anthropic/claude-haiku-5.5`, and additional Nous catalog rows.
   The synthetic server recorded **12 model reads**. Selecting the first row produced
   **`anthropic/claude-fable-5.2` / `Nous Portal` / `1M tokens`** and
   **`Runs on a custom endpoint. Change it on the gateway.`**
   (`final-model-selected2.png`). Sign-in itself did not silently select a chat model; the model was
   explicitly selected in Model management for the inference proof.
5. **Usable cloud response:** a real new Ares chat using that Nous route sent **`NOUS_CLOUD_PROBE`**
   and rendered the normal assistant bubble **`NOUS-SCRIPTED-CLOUD-OK`**
   (`final-cloud-response2.png` / `.xml`). The final stub status recorded **1 device request, 14 device
   polls, 12 model reads, and 2 inference calls** (setup/validation plus the visible chat), with zero
   token refreshes. No real inference credential was involved.

Denied, expired, and host-error terminal messages plus Retry were exercised by the real-HTTP Flutter
loopback tests, including a successful Retry after denial/expiry. A separate emulator denial/expiry
run was not performed.

### Browser-return limitation (not claimed as fixed)

On this shared emulator, returning from Chrome with either Android Back or an explicit Ares activity
launch landed on **New chat**, not the previously pushed Provider sign-in route. The previous worker's
last screenshot has the same result. Therefore this run **does not claim same-route visual
`Connected`-after-Chrome proof**. The `Connected` screenshot above came from a subsequent fresh flow
approved while Provider sign-in remained foreground; it directly proves the host-catalog readback and
terminal UI, while the widget/real-HTTP tests separately prove immediate resume polling. Route loss on
external-browser return remains an emulator-observed limitation requiring separate investigation.

The AVD itself exited twice around Chrome use, with QEMU hanging-thread diagnostics in the emulator
logs. It was restarted only on port 5580 and left running at handoff. These infrastructure/lifecycle
issues are not relabelled as OAuth success.

## Cleanup

Only the Ares package was force-stopped. The pre-proof `config.yaml`, `auth.json`, and `.env` were
restored byte-for-byte from the previous worker's backup before that backup was removed. The synthetic
CA and all loopback portal/inference/`SSL_CERT_FILE` overrides were removed. The renamed GGUF was
restored as `Qwen3-0.6B-Q8_0.gguf`, size **639446688 bytes**, SHA-256
**`9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031`**.
The adb reverse rule and stub were removed/stopped. The emulator was not killed.

## Honest limits

- This is scripted OAuth and scripted inference, **not a real Nous account, token refresh, or provider
  network proof**. The JWTs and refresh tokens are synthetic test values.
- Browser PKCE / OpenAI-Codex, Qwen legacy CLI, Anthropic, and Claude Code still require their documented
  host-side setup. This change neither automates nor relaxes those flows.
- No physical-device, real-cloud-account, release/Play, or production-signature verification was done.
- Same-route return from Chrome is limited as described above; emulator denial/expiry was not separately
  captured, though those paths pass the real-HTTP tests.
