# Local Hermes: recovering after the runtime is stopped in the background

Branch `fix/local-runtime-resume-recovery`, base `6e6d8879`.

## Problem (emulator finding)

`docs/ng-runtime-refresh-apk.md` reports this on emulator-5580: while Ares was in the
background the local runtime went to *Stopped* and ActivityManager froze
`:local_hermes`. When Ares came back, the chat stayed on
`Reconnecting… Connection refused … :40265`, and **Retry** did not recover.
Only Settings → Local Hermes → **Use this device** restarted the runtime and
rebound the chat.

## Root cause

Three things combined:

1. **The native side stops the worker on background, and that is intended.**
   `LocalRuntimeBridge.onTrimMemory` stops the runtime at any
   level `>= TRIM_MEMORY_RUNNING_CRITICAL` (15). `TRIM_MEMORY_UI_HIDDEN` is 20,
   so the worker is stopped when Ares leaves the foreground. That enforces the
   foreground-only policy. The bridge unbinds, and the now-cached
   `:local_hermes` process is frozen or reaped. A restart always rotates the
   loopback port and the session token: `start_local_hermes` mints a new
   `secrets.token_urlsafe` and binds a new OS-assigned socket.
2. **Dart learned the runtime was gone but nothing acted on it.**
   `LocalRuntimeController` received `running:false` and cleared its live
   port and token. However, `NextGenHome` checked `matchesLiveEndpoint` only
   inside `_use()`, which runs on cold start, account switch, or *Use this
   device*. No foreground-return path called it.
3. **Retry only redialed the dead port.** The chat banner called
   `NextGenGateway.retry()`. That skips the socket backoff and redials the
   saved connection's port (40265) with the old token. The gateway's
   connection is immutable and the saved account still held the stale
   endpoint. So no number of Retries could reach the restarted runtime, and
   none of them started it.

## Fix (Dart only; no Kotlin, lock, catalog or config changes)

- `LocalRuntimeController.verifyLiveEndpoint(connection)` re-reads native
  status and requires it to still claim this exact port and token. It then
  probes `GET /api/local-runtime/ready` on 127.0.0.1 with the account's own
  `X-Hermes-Session-Token`. It never starts, stops or downloads anything.
- `NextGenGateway`:
  - `requestRetry()` is used by the chat banner. For a local-device gateway
    that has a recovery owner, it delegates to that owner. Remote accounts are
    unchanged and still use `retry()`.
  - `beginLocalRuntimeRecovery(status)` and
    `endLocalRuntimeRecovery({failure})` park the socket loop while the
    runtime starts. It uses the existing `stop()` path, so waiters fail as on
    a dropped socket and nothing is resent. The status is shown as
    *Connecting… Starting Local Hermes…*. Afterwards the loop either
    reconnects to the same verified endpoint or shows the failure with Retry.
  - While recovery is in progress, `start()` does nothing. So `retry()`,
    `connected()`, the main page's foreground retry and sleep wake cannot
    restart the loop on the dead port. Release reuses the existing
    `stop()`/`start()` semantics of the sleep/wake path unchanged.
- `NextGenHome._recoverLocalRuntime(gateway, explicit:)` is single-flight per
  gateway. It is fenced by generation, gateway identity and disposal:
  - It is triggered on foreground return when the current gateway is
    local-device, and by the chat Retry through `onLocalRuntimeRetry`.
  - On foreground return, a connected socket whose endpoint still matches is
    left alone. Ares does not probe a runtime that may be busy generating.
  - If the endpoint is healthy, only the transport reconnects. The open chat
    keeps its owner and its receipt/WAL state.
  - If it is unhealthy and Ares is still in the foreground, it holds the
    gateway with *Starting Local Hermes…* and calls the existing
    `ensureRunningAndBind` path, which starts the runtime through
    `LocalRuntimeBridge` → `LocalRuntimeService`, verifies readiness and saves
    the stable local account.
  - If the endpoint is unchanged (a thawed worker answered `already_running`),
    the same gateway reconnects.
  - If the endpoint rotated, it rebinds with
    `_use(updated, force: true, revokeSiblings: true)`, the same path *Use
    this device* takes. The new gateway reopens the last chat from the
    runtime's durable history.
  - If the start fails, the chat banner shows the error and Retry tries again.
  - The runtime is never started while Ares is in the background.

Nothing was added for background inference and no foreground service was
added. Remote-server behaviour is unchanged. The remote control tests assert
that the local platform is never touched and nothing is probed.

## Data-safety properties

- The transcript is durable in the runtime's `state.db`. The rebound gateway
  reopens the same chat via `launchSession`. While the runtime restarts, the
  chat stays mounted and visible.
- An in-flight turn interrupted by the freeze stays under the existing
  retained-owner, receipt and WAL policy, with no automatic resend. A
  real-loopback test checks that the restarted runtime receives zero
  `prompt.submit` frames after rebinding.
- Owner, account and socket fences are kept. Recovery publishes nothing if
  the gateway was replaced, disposed, signed out or switched (including
  A→B→A, because it compares object identity). `ensureRunningAndBind` keeps
  its controller-generation and `isCurrent` fences around the
  secure-credential write.

## Tests

- `test/local_runtime_resume_recovery_test.dart` contains NextGenHome widget
  tests. Only the platform channel (`LocalRuntimePlatform`) is faked.
  - **RED against unchanged production code:** 4 assertion failures, each
    `startRuntimeCalls` expected 2, actual 1. They cover foreground return,
    chat Retry with *Starting Local Hermes…*, a failed restart followed by a
    second Retry, and a background bounce before the health check.
  - The 3 controls passed on both runs: healthy foreground, Retry against a
    healthy runtime, and the remote gateway.
  - GREEN after the fix: 7/7.
- `test/local_runtime_resume_loopback_test.dart` uses real loopback HTTP and
  WebSocket, with the production `defaultLocalHealthProbe`. It covers:
  - the credentialed readiness probe, and detection of dead and stopped
    runtimes;
  - the recovery hold, which does not redial, then reconnecting over a real
    WS;
  - no resend of an interrupted turn after rebinding to a restarted runtime.

  These tests target new APIs, so against the old code they only fail to
  compile; they are not behavioural RED. 3/3 pass.
- Existing `local_runtime_integration_test.dart` and the related
  connection/reconnect/NextGenHome suites: see the commit report.

## Residual limits

- No emulator or device verification of this change; it was not required and
  the shared AVD was not used. Actual freezer, thaw and trim timing on
  devices is unverified.
- A worker that is frozen while still bound and never thaws will block the
  native start RPC for up to its timeouts (15 s bind, 90 s start) before the
  failure shows. If a thawed worker returns `already_running` but fails
  readiness, the controller stops it and reports `health_check_failed`. The
  next Retry then does a clean start; there is no automatic second attempt.
- Rebinding to a rotated endpoint replaces the gateway. Chat controller state
  that exists only in memory is rebuilt from durable history and WAL
  receipts, as after a process death. A turn the runtime lost while frozen
  shows as uncertain or failed; it is never resent.
- Release after a hold relies on the existing `stop()`/`start()` transport
  semantics, the same as sleep/wake. A loop-epoch guard was tried and
  reverted: it changed established reconnect behaviour that
  `normal_gateway_review_regression_test` "recovered failed/interrupted
  remains authoritative" depends on.
- Recovery runs on foreground return and on user Retry only. A runtime stopped
  for memory pressure while Ares stays visible waits for Retry. This avoids a
  restart loop under memory pressure.
