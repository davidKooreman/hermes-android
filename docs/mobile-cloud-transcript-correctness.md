# Mobile cloud transcript receipt correctness

Follow-up to the integrated candidate's transcript limit. Base:
`d6e96a2dabac00370753a278be9dd8972f674b60`. This is a Dart source and loopback-test fix;
it is not a rebuilt APK or a new emulator/cloud-account proof.

## Real legacy wire diagnosis

An ignored diagnostic drove the exact integrated Hermes standalone `/api/ws` server with a real
AIAgent tool round and then read its real session-history endpoint. It established all of the
following; none is inferred from the visible tool result:

- `gateway.ready` does **not** advertise session authority, so this is the legacy TUI path.
- `message.start` / `message.delta` carry `turn_id` inside `payload`; `message.complete` has no
  envelope `turn_id`.
- The streamed final delta began with `\n\n`, while `message.complete.text` was trimmed.
- `message.complete` had `status: complete` and a complete `persisted_turn` naming rows
  `[1, 2, 3, 4]` (user, assistant tool call, tool result, final assistant).
- History returned all four addressed rows in order; the final row had `finish_reason: stop`.

The retained owner already used `persisted_turn` for exact received-to-saved handover. Its separate
lifecycle-success gate, however, required byte equality between the raw streamed text and
`message.complete.text`. The server's valid leading-whitespace normalization therefore left
`_ownedSuccessfulCompletion` false. Resume legitimately reported only `idle`, so recovery settled
`reconciledUnknown` and `NgChatController` displayed the outcome-unconfirmed banner despite the
positive receipt and fully confirmed history.

Root cause: `lib/core/services/normal_gateway_application_session.dart`, in the ID-less
`message.complete` receipt gate around line 2787. The fix returns whether `_capturePersistedTurn`
accepted a complete receipt and permits leading/trailing whitespace normalization **only** when
that receipt exists and the trimmed completion still selects the observed stream. A missing or
partial receipt keeps the old exact-byte requirement; unrelated completion text remains unknown.
No receipt is synthesized from SQLite contents, idle state, tool success, or equal prose.

## RED → GREEN

`test/mobile_cloud_transcript_correctness_test.dart` uses the real loopback HTTP/WS client and
native composer. It reproduces the proof stub's Python call (`1024`), tool events, streamed final
text, trimmed completion, whole-turn row receipt, and saved tool-round rows.

- **Before:** the exact case failed with expected `chat.error == null`, actual
  **“The turn’s outcome could not be confirmed. Open the chat to check.”** The assertion was not
  relaxed.
- **After:** one local prompt, one final assistant, one tool step, no received-unconfirmed copy,
  no outcome-unconfirmed banner, and a known completed (not interrupted/failed) turn. The same
  shape remains after explicit history reload, foreground resync, and an actual socket reconnect;
  only one prompt was physically submitted.

`test/normal_gateway_response_presentation_test.dart` adds focused controls: complete receipt +
stock trimming settles once; absent/partial receipts stay unknown; a complete receipt with
unrelated completion text stays unknown.

## Verification

All Flutter commands used the shared slot wrapper, `--no-pub -j1 --reporter json` for JSON runs,
real exit codes, and terminal `done` checks.

- Transcript/retained-owner selection, 8 files: **141 visible, 141 passed**, 8 hidden, 0 skipped,
  0 errors, 0 unfinished, terminal success, exit 0.
- Requested keyboard + generation-speed/live + phone + local-full files, transcript regressions,
  and known-failure controls, 27 files: **427 visible, 413 passed / 14 failed**, 29 hidden,
  0 skipped, 0 unfinished, terminal done, exit 1.
- The 14 failed names are exactly the integration report's existing set: composer review ×7,
  context meter ×2, attachment keyboard reorder, tiny IME viewport, named endpoint protection,
  api_url/user-defined rows, and missing mTLS identity. **No new failed name.**
- `flutter analyze --no-pub --fatal-infos`: **No issues found**, exit 0.

## Remaining limits

- The historical emulator APK still contains the old code. Repackage and rerun the device-account
  cloud tool turns before claiming an on-device visual fix; no new screenshot is asserted here.
- Legacy completions without a complete persisted receipt cannot safely converge an unrelated
  canonical row merely by equal text. They retain the explicit received/match-unconfirmed state.
- The real-server diagnostic used a scripted model, not a real cloud provider/account. This change
  does not alter the runtime, provider closure, phone tools, background registration, or cron.

## Mixed-model follow-up

The separate mixed local→cloud defect was traced to the legacy server's model-switch pivot suppressing
the next turn's `persisted_turn`, not to a session-alias change. The essential producer fix and exact
real-wire/Flutter evidence are documented in
[`mobile-mixed-transcript-correctness.md`](mobile-mixed-transcript-correctness.md). This document's
receipt gates were not relaxed for that fix.
